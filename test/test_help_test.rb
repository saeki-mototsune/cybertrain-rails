require_relative "test_helper"
require "tmpdir"
require "active_record"
require "active_support/test_case"
require "cybertrain/rails/test_help"

# Cybertrain::Rails::TestHelper.server_unreachable, on the process's own
# configuration and supervisor, as an application's tests use it.
class TestHelpTest < Minitest::Test
  def setup
    Cybertrain::Rails.reset!
    @upstream = CybertrainRailsTest::Upstream.new
    @config = Cybertrain::Rails.config
    @config.port = @upstream.port
    @proxy = Cybertrain::Rails.proxy
  end

  def teardown
    Cybertrain::Rails.reset!
    @upstream.shutdown
  end

  def status
    @proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))[0]
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def test_requests_fail_at_once_inside_the_block_and_are_answered_again_after_it
    assert_equal 200, status
    seen = []
    @config.on_unreachable = lambda do |_env, error|
      seen << error.class
      nil
    end
    inside = Cybertrain::Rails::TestHelper.server_unreachable do
      refute_equal @upstream.port, @config.port
      status
    end
    assert_equal 502, inside
    assert_equal [Cybertrain::Rails::BadGateway], seen
    assert_equal @upstream.port, @config.port
    assert_nil @config.spawn
    assert_equal 200, status
  end

  # After TestHelper.start_server the configuration starts a server and
  # waits ten minutes for it, and the supervisor holds a live one: a
  # request to a dead port would wait all of boot_timeout and end as
  # Unavailable. Inside the block nothing is started or waited for.
  def test_no_wait_for_a_server_the_test_process_started
    @config.root = Dir.tmpdir
    @config.command = [RbConfig.ruby, "-e", "sleep"]
    @config.spawn = true
    @config.boot_timeout = 600
    pid = Cybertrain::Rails.supervisor.start
    started = monotonic
    assert_equal 502, Cybertrain::Rails::TestHelper.server_unreachable { status }
    assert_operator monotonic - started, :<, 5
    assert_equal [true, 600, @upstream.port], [@config.spawn, @config.boot_timeout, @config.port]
    assert_equal pid, Cybertrain::Rails.supervisor.pid
    assert Cybertrain::Rails.supervisor.alive?
    assert_equal 200, status
  end

  def test_the_configuration_comes_back_when_the_block_raises
    assert_raises(RuntimeError) { Cybertrain::Rails::TestHelper.server_unreachable { raise "failed" } }
    assert_equal @upstream.port, @config.port
    assert_equal 200, status
    assert_raises(ArgumentError) { Cybertrain::Rails::TestHelper.server_unreachable }
  end

  # assert_headers_match_rails, in a test class that has no setup (so the
  # include starts no server): each request reaches the Rails route drawn
  # after the cybertrain one, then cybertrain.
  class Comparison
    include Minitest::Assertions
    include Cybertrain::Rails::TestHelper
    attr_accessor :assertions, :response

    def initialize(routes)
      @routes = routes
      self.assertions = 0
    end

    def get(path)
      self.response = Rack::MockRequest.new(@routes).get(path)
    end
  end

  def test_assert_headers_match_rails
    rails = ->(_env) { [200, { "content-type" => "text/plain; charset=utf-8", "x-from" => "rails" }, ["fixed body"]] }
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      cybertrain { get "/fixed" }
      get "/fixed", to: rails
    end
    @config.spawn = false
    comparison = Comparison.new(routes)
    error = assert_raises(Minitest::Assertion) { comparison.assert_headers_match_rails { comparison.get("/fixed") } }
    assert_match(/x-from: Rails "rails", cybertrain none/, error.message)
    # The response left is cybertrain's.
    assert_equal "fixed body", comparison.response.body
    assert_nil comparison.response.headers["x-from"]
    assert @config.routes_enabled?
    comparison.assert_headers_match_rails(ignore: ["X-From"]) { comparison.get("/fixed") }
  end

end

# Cybertrain::Rails::TestHelper.start_server against stand-in commands: what
# a server that cannot start costs, and that test processes start in turn.
class TestHelpStartTest < Minitest::Test
  Helper = Cybertrain::Rails::TestHelper

  def setup
    Cybertrain::Rails.reset!
    Helper.reset!
    @dir = Dir.mktmpdir
    @config = Cybertrain::Rails.config
    @config.root = @dir
    # No shared database: `cybertrain db migrate` runs first, here `true`.
    @config.cli = "true"
  end

  def teardown
    Cybertrain::Rails.supervisor.stop
    Helper.reset!
    Cybertrain::Rails.reset!
    FileUtils.rm_rf(@dir)
  end

  # Each start counts itself in a file: the second test must not add one.
  def test_a_server_that_failed_to_start_is_not_started_again
    @config.command = [RbConfig.ruby, "-e", 'File.write("starts", "x", mode: "a"); exit 1']
    first = assert_raises(Cybertrain::Rails::Unavailable) { Helper.start_server }
    assert_includes first.message, "exited before it answered"
    again = assert_raises(Cybertrain::Rails::Unavailable) { Helper.start_server }
    assert_same first, again
    assert_equal "x", File.read(File.join(@dir, "starts"))
    # reset! forgets it.
    Helper.reset!
    assert_raises(Cybertrain::Rails::Unavailable) { Helper.start_server }
    assert_equal "xx", File.read(File.join(@dir, "starts"))
  end

  # Another process holds the application's start lock: start_server waits
  # for it, so two test processes never build the application at once.
  def test_start_waits_for_another_process_holding_the_start_lock
    @config.command = [RbConfig.ruby, "-e", 'File.write("started-at", Process.clock_gettime(Process::CLOCK_REALTIME).to_s); exit 1']
    FileUtils.mkdir_p(File.join(@dir, "tmp"))
    lock = File.join(@dir, Helper::START_LOCK)
    holder = spawn(RbConfig.ruby, "-e", <<~RUBY, lock, File.join(@dir, "held"))
      File.open(ARGV[0], File::RDWR | File::CREAT) do |f|
        f.flock(File::LOCK_EX)
        File.write(ARGV[1], "")
        sleep 1
        File.write(ARGV[1], Process.clock_gettime(Process::CLOCK_REALTIME).to_s)
      end
    RUBY
    sleep 0.02 until File.exist?(File.join(@dir, "held"))
    assert_raises(Cybertrain::Rails::Unavailable) { Helper.start_server }
    Process.wait(holder)
    released = Float(File.read(File.join(@dir, "held")))
    assert_operator Float(File.read(File.join(@dir, "started-at"))), :>=, released
  end
end

# Cybertrain::Rails::TestHelper's cleanup after a test, on a SQLite
# database of ActiveRecord::Base's.
class TestHelpCleanupTest < Minitest::Test
  Helper = Cybertrain::Rails::TestHelper

  def setup
    Cybertrain::Rails.reset!
    Helper.reset!
    @dir = Dir.mktmpdir
    ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: File.join(@dir, "test.sqlite3"))
    ActiveRecord::Schema.verbose = false
    ActiveRecord::Schema.define(version: 1) do
      create_table(:authors) { |t| t.string :name }
      # A foreign key the deletion order would break (authors go first).
      create_table(:books) { |t| t.references :author, foreign_key: true }
      create_table(:cybertrain_jobs) { |t| t.string :name }
      create_table(:countries) { |t| t.string :name }
    end
    connection.execute("INSERT INTO authors (id, name) VALUES (1, 'a')")
    connection.execute("INSERT INTO books (author_id) VALUES (1)")
    connection.execute("INSERT INTO cybertrain_jobs (name) VALUES ('job')")
    connection.execute("INSERT INTO countries (name) VALUES ('jp')")
  end

  def teardown
    ActiveRecord::Base.connection_pool.disconnect!
    ActiveRecord::Base.remove_connection
    FileUtils.rm_rf(@dir)
    Helper.reset!
    Cybertrain::Rails.reset!
  end

  def connection = ActiveRecord::Base.connection_pool.lease_connection

  def counts
    %w[authors books cybertrain_jobs countries schema_migrations ar_internal_metadata].to_h do |table|
      [table, connection.select_value("SELECT COUNT(*) FROM #{table}")]
    end
  end

  def test_clean_database_deletes_every_row_but_the_kept_tables
    assert connection.foreign_keys("books").any?
    Helper.keep_tables = [:countries]
    Helper.clean_database!
    assert_equal({ "authors" => 0, "books" => 0, "cybertrain_jobs" => 1, "countries" => 1,
                   "schema_migrations" => 1, "ar_internal_metadata" => 1 }, counts)
    Helper.keep_tables = []
    Helper.clean_database!
    assert_equal 0, counts["countries"]
  end

  def test_cleanup_nil_leaves_the_rows
    assert_equal :deletion, Helper.cleanup
    Helper.cleanup = nil
    Helper.after_test
    assert_equal 1, counts["authors"]
    Helper.cleanup = "deletion"
    Helper.after_test
    assert_equal 0, counts["authors"]
    assert_raises(ArgumentError) { Helper.cleanup = :truncation }
  end

  # The server has a connection of its own: nothing to roll back.
  def test_cleanup_transaction_deletes_with_the_server
    Helper.cleanup = :transaction
    Helper.after_test
    assert_equal 0, counts["authors"]
  end

  # The comparison run against the Rails controllers: nothing to clean up
  # after (the tests keep their transactions), no server to start.
  def test_routes_off_neither_clean_nor_start
    config = Cybertrain::Rails.config
    config.routes_enabled = false
    port = config.port
    Helper.after_test
    assert_equal 1, counts["authors"]
    Helper.start_server
    assert_equal [port, nil, false], [config.port, config.spawn, config.test_clock]
    assert_nil Cybertrain::Rails.supervisor.pid
  end

  # Rails runs each test in its executor (executor_around_test_case), which
  # turns Active Record's query cache on; the server's writes do not clear it.
  def test_an_including_test_case_reads_what_the_server_wrote
    database = File.join(@dir, "test.sqlite3")
    counts = []
    klass = Class.new(ActiveSupport::TestCase) do
      define_method(:test_counts_twice) do
        count = -> { ActiveRecord::Base.connection_pool.lease_connection.select_value("SELECT COUNT(*) FROM authors") }
        counts << count.call
        server = SQLite3::Database.new(database)
        server.execute("INSERT INTO authors (name) VALUES ('b')")
        server.close
        counts << count.call
        pass
      end
    end
    klass.include(Helper)
    Helper.instance_variable_set(:@started, true)
    ActiveRecord::Base.connection_pool.enable_query_cache!
    result = klass.new("test_counts_twice").run
    assert_predicate result, :passed?, result.failures.map(&:message).join("\n")
    assert_equal [1, 2], counts
  ensure
    Minitest::Runnable.runnables.delete(klass)
  end

  # A Minitest class that includes the module: no transactions, and every
  # row the test left deleted in its teardown.
  def test_an_including_test_case_cleans_up_after_each_test
    klass = Class.new(ActiveSupport::TestCase) do
      class_attribute :use_transactional_tests, default: true
      define_method(:test_creates_a_row) do
        ActiveRecord::Base.connection_pool.lease_connection.execute("INSERT INTO authors (name) VALUES ('b')")
        pass
      end
    end
    klass.include(Helper)
    assert_equal false, klass.use_transactional_tests
    # start_server has nothing to start here.
    Helper.instance_variable_set(:@started, true)
    result = klass.new("test_creates_a_row").run
    assert_predicate result, :passed?, result.failures.map(&:message).join("\n")
    assert_equal 0, counts["authors"]
    assert_equal 1, counts["cybertrain_jobs"]
  ensure
    Minitest::Runnable.runnables.delete(klass)
  end
end
