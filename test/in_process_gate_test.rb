require_relative "test_helper"
require_relative "in_process_app"
require "sqlite3"
require "tmpdir"

# Rails and cybertrain on one SQLite file in one process, each with its own
# copy of the SQLite library, from two threads (InProcess::Gate). Needs the
# framework, as test/in_process_test.rb does, and is skipped without it.
class InProcessGateTest < Minitest::Test
  include CybertrainRailsTest::InProcessApp::Child

  ROUNDS = 300
  TABLES = <<~RUBY.freeze
    ActiveRecord::Schema.verbose = false
    ActiveRecord::Schema.define(version: 1) do
      create_table(:articles) do |t|
        t.string :title
        t.text :body
        t.string :cover_key, :cover_filename, :cover_content_type, :cover_checksum, null: false, default: ""
        t.integer :cover_byte_size, null: false, default: 0
        t.timestamps
      end
      create_table(:comments) { |t| t.string(:commenter); t.text(:body); t.integer(:article_id); t.timestamps }
      create_table(:notes) { |t| t.string(:text) }
    end
    class Note < ActiveRecord::Base; end
    BODY = "a body long enough " * 40
    def article(title) = Article.new(title: title, body: BODY).tap { |made| made.save or raise(made.errors.full_messages.inspect) }
    def attempt = yield.then { nil } rescue "\#{$!.class}: \#{$!.message}"
  RUBY
  # Both sides ask for WAL: a rollback journal is what they are left with
  # where it cannot be had.
  JOURNAL = <<~RUBY.freeze
    mode = ENV.fetch("JOURNAL")
    require "active_record/connection_adapters/sqlite3_adapter"
    # Rails sets it by the first from 8.0 on, by the second before.
    SQLite3::Database.prepend(Module.new { define_method(:journal_mode=) { |_| super(mode) } })
    ActiveRecord::ConnectionAdapters::SQLite3Adapter.prepend(Module.new do
      define_method(:raw_execute) { |sql, *rest, **more, &block| super(sql.sub("journal_mode = WAL", "journal_mode = \#{mode}"), *rest, **more, &block) }
    end)
    Cybertrain::DB::Connection.prepend(Module.new do
      define_method(:exec_script) { |sql| super(sql.sub("journal_mode=WAL", "journal_mode=\#{mode}")) }
    end)
    ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
    Note.count
  RUBY

  def self.app = CybertrainRailsTest::InProcessApp.app

  def setup
    skip CybertrainRailsTest::InProcessApp::MISSING unless CybertrainRailsTest::InProcessApp::FRAMEWORK
  end

  def shared(script, **env)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "rails_test.sqlite3")
      seen, printed = boot(TABLES + script, "SHARE_DB" => "1", "DB_PATH" => path, **env)
      assert_nil seen["error"], printed
      yield seen, path
    end
  end

  def query(path, sql)
    db = SQLite3::Database.new(path)
    db.execute(sql).flatten
  ensure
    db&.close
  end

  %w[delete wal].each do |journal|
    define_method("test_two_threads_write_at_once_in_#{journal}_mode") do
      shared(JOURNAL + <<~RUBY, "JOURNAL" => journal, "ROUNDS" => ROUNDS.to_s) do |seen, path|
        Cybertrain::Rails::InProcess.boot!
        rounds = Integer(ENV.fetch("ROUNDS"))
        work = [
          ->(n) { Note.transaction { 2.times { Note.create!(text: "note \#{n} \#{BODY}") } }; Note.count },
          ->(n) { Cybertrain::DB.transaction { 2.times { |i| article("Article \#{n}-\#{i}") } }; Article.count },
          ->(n) { get("/articles/1.json") if n % 10 == 0 },
        ]
        threads = work.map { |job| Thread.new { (1..rounds).filter_map { |n| attempt { job.(n) } } } }
        out["errors"] = threads.flat_map(&:value).tally
        out["journal"] = Note.connection.select_value("PRAGMA journal_mode")
        out["seen"] = [Note.count, Article.count]
      RUBY
        counts = [ROUNDS * 2, ROUNDS * 2]
        intact = begin
          [query(path, "PRAGMA integrity_check"), query(path, "SELECT COUNT(*) FROM notes") + query(path, "SELECT COUNT(*) FROM articles")]
        rescue SQLite3::Exception => e
          [e.message, nil]
        end
        assert_equal [{}, ["ok"], counts, counts, journal], [seen["errors"], *intact, seen["seen"], seen["journal"]]
      end
    end
  end

  # The last connection of a copy to close ends the write-ahead log, unseen
  # by the other copy, which would go on writing to the deleted file.
  def test_active_record_disconnects_and_connects_again
    shared(<<~RUBY) do |seen, path|
      Cybertrain::Rails::InProcess.boot!
      article("One")
      Note.create!(text: "one")
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      article("Two")
      Note.create!(text: "two")
      article("Three")
      out["counts"] = [Note.count, Article.count, Note.connection.select_value("SELECT COUNT(*) FROM articles")]
    RUBY
      assert_equal [2, 3, 3], seen["counts"]
      assert_equal ["ok"], query(path, "PRAGMA integrity_check")
      assert_equal [3], query(path, "SELECT COUNT(*) FROM articles")
    end
  end

  # Limits short enough for a test.
  WAITS = <<~RUBY.freeze
    gate = Cybertrain::Rails::InProcess::Gate
    { OPEN_LIMIT: 0.5, WORK_LIMIT: 1 }.each { |name, seconds| gate.send(:remove_const, name); gate.const_set(name, seconds) }
    Cybertrain::Rails::InProcess.boot!
    out["installed"] = gate.installed?
    def elsewhere(&) = Thread.new(&).join
  RUBY

  def test_a_thread_that_waits_too_long_is_told_who_has_the_file_and_what_to_do
    shared(WAITS + <<~RUBY) do |seen|
      Note.transaction do
        Note.create!(text: "one")
        elsewhere { out["request"] = attempt { get("/articles/1.json") } }
        elsewhere { out["read"] = attempt { Article.count } }
      end
      out["after"] = attempt { elsewhere { get("/articles") } }
      Cybertrain::DB.transaction do
        article("One")
        elsewhere { out["rails"] = attempt { Note.count } }
      end
      Cybertrain::DB.with { elsewhere { out["work"] = attempt { Note.count } } }
      elsewhere { out["later"] = attempt { Note.create!(text: "two") } }
    RUBY
      assert_equal true, seen["installed"]
      assert_match(/\ACybertrain::Rails::InProcess::Error: GET \/articles\/1\.json waited 0\.5 seconds .*Active Record, which has a transaction open.*tag the example `cybertrain: true`/, seen["request"])
      assert_match(/: the cybertrain application waited 0\.5 seconds .*Active Record/, seen["read"])
      assert_match(/: Active Record waited 0\.5 seconds .*the cybertrain application, which has a transaction open.*End the transaction/, seen["rails"])
      assert_match(/: Active Record waited 1 seconds .*the cybertrain application, which is still at work/, seen["work"])
      assert_equal [nil, nil], seen.values_at("after", "later")
    end
  end

  # The place is the example's: the first frame in the application.
  def test_the_error_names_where_the_transaction_began
    fresh_app do |app|
      FileUtils.mkdir_p(File.join(app, "spec"))
      File.write(File.join(app, "spec/place.rb"), "def begin_here(connection)\n  connection.execute(\"BEGIN\")\n  yield\nend\n")
      path = File.join(app, "storage/rails_test.sqlite3")
      seen, printed = boot(TABLES + WAITS + <<~RUBY, app: app, "SHARE_DB" => "1", "DB_PATH" => path)
        require "./spec/place"
        begin_here(Note.connection) do
          elsewhere { out["error_of"] = attempt { Article.count } }
          Note.connection.execute("ROLLBACK")
          elsewhere { out["after"] = attempt { Article.count } }
        end
      RUBY
      assert_nil seen["error"], printed
      assert_match(%r{a transaction open, begun at spec/place\.rb:2; its thread is at spec/place\.rb:3\.}, seen["error_of"])
      assert_nil seen["after"]
    end
  end

  # However it ends: the thread that waits goes on, and what follows too.
  def test_a_transaction_that_ends_lets_the_other_side_in
    shared(WAITS + <<~RUBY) do |seen|
      ends = {
        "commit" => -> { Note.transaction { Note.create!(text: "a") } },
        "rollback" => -> { Note.transaction { Note.create!(text: "b"); raise ActiveRecord::Rollback } },
        "error" => -> { Note.transaction { Note.create!(text: "c"); raise "no" } rescue nil },
        "disconnect" => -> { Note.connection.execute("BEGIN IMMEDIATE"); Note.connection.disconnect! },
        "reset" => -> { Note.connection.execute("BEGIN IMMEDIATE"); Note.connection.reset! },
        "failed begin" => -> { Note.connection.execute("BEGIN IMMEDIATE NONSENSE") rescue nil },
        "raw" => -> { Note.connection.execute("BEGIN"); Note.connection.raw_connection.execute("COMMIT"); Note.count },
        "cybertrain" => -> { Cybertrain::DB.transaction { article("Rolled back"); raise "no" } rescue nil },
        "cybertrain reconnects" => lambda {
          Cybertrain::DB.begin_test_transaction
          Cybertrain::DB.connect(Cybertrain.config.database_path)
          Cybertrain::DB.rollback_test_transaction
        },
      }
      out["other"] = ends.transform_values do |work|
        work.call
        errors = []
        elsewhere { errors << attempt { article("Other \#{rand}") } << attempt { Note.count } }
        errors.compact
      end
      # The other one waits, and is let in.
      waiting = nil
      Note.transaction do
        Note.create!(text: "d")
        waiting = Thread.new { attempt { article("Waited") } }
        sleep 0.2
      end
      out["waited"] = waiting.value
      out["holds"] = gate.instance_variable_get(:@holds).size
    RUBY
      assert_equal [], seen["other"].reject { |_, errors| errors.empty? }.to_a
      assert_nil seen["waited"]
      assert_equal 0, seen["holds"]
    end
  end

  # One thread at a time is safe, and one side with itself.
  def test_a_thread_enters_on_both_sides_and_a_side_with_several_threads
    shared(WAITS + <<~RUBY) do |seen|
      Note.create!(text: "one")
      out["inside"] = Note.transaction { [Article.count, get("/plain/echo").status, Note.count] }
      out["cybertrain"] = Cybertrain::DB.transaction { article("One"); [Note.count, Article.count] }
      Note.transaction { Note.count; elsewhere { out["rails"] = attempt { Note.count } } }
      Cybertrain::DB.with { elsewhere { out["request"] = attempt { get("/articles/1.json") } } }
      # Rails gives a test's threads its one connection: the transaction is
      # the test's, whichever thread sent the first statement.
      Note.connection.execute("BEGIN IMMEDIATE")
      connection = Note.connection
      elsewhere { out["pinned"] = attempt { connection.select_value("SELECT COUNT(*) FROM notes") } }
      out["own"] = attempt { Article.count }
      connection.execute("COMMIT")
    RUBY
      assert_equal [[0, 200, 1], [1, 1]], seen.values_at("inside", "cybertrain")
      assert_equal [nil] * 4, seen.values_at("rails", "request", "pinned", "own")
    end
  end

  def test_no_gate_without_a_shared_file_or_with_one_library
    seen, = boot(<<~RUBY)
      Cybertrain::Rails::InProcess.boot!
      out["installed"] = Cybertrain::Rails::InProcess::Gate.installed?
      out["prepended"] = Cybertrain::DB::Pool.include?(Cybertrain::Rails::InProcess::Gate::Pool)
    RUBY
    assert_equal [false, false], seen.values_at("installed", "prepended")
    # The framework's connection on both sides stands for a gem built with
    # the system's library.
    shared(<<~RUBY) do |same|
      theirs = Class.new do
        define_method(:initialize) { |path| @connection = Cybertrain::DB::Connection.new(path) }
        define_method(:execute) { |sql| @connection.exec_script(sql) rescue raise(SQLite3::BusyException, $!.message) }
        define_method(:close) { @connection.close }
      end
      gate = Cybertrain::Rails::InProcess::Gate
      out["two"] = gate.send(:one_library?)
      real = SQLite3::Database
      SQLite3.send(:remove_const, :Database)
      SQLite3::Database = theirs
      out["one"] = gate.send(:one_library?)
      gate.install(ENV["DB_PATH"])
      SQLite3.send(:remove_const, :Database)
      SQLite3::Database = real
      out["installed"] = gate.installed?
    RUBY
      assert_equal [false, true, false], same.values_at("two", "one", "installed")
    end
  end
end
