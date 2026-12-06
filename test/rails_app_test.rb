require_relative "test_helper"
require "open3"
require "tmpdir"

# Boots test/fixtures/rails_app, a minimal Rails application, in a child
# process (Rails keeps one application per process).
class RailsAppTest < Minitest::Test
  APP = File.expand_path("fixtures/rails_app", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @log = File.join(@dir, "cli.log")
    @cli = File.join(@dir, "fake-cybertrain")
    File.write(@cli, "#!/bin/sh\necho \"$(pwd) $*${CYBERTRAIN_DATABASE:+ db=$CYBERTRAIN_DATABASE}\" >> #{@log}\n")
    File.chmod(0o755, @cli)
    @upstream = CybertrainRailsTest::Upstream.new
  end

  def teardown
    @upstream.shutdown
    FileUtils.rm_rf(@dir)
  end

  def run_in_app(script, extra_env = {})
    env = { "FAKE_CLI" => @cli, "CTRAIN_PORT" => @upstream.port.to_s, "RAILS_ENV" => "development",
            "DB_PATH" => File.join(@dir, "development.sqlite3") }.merge(extra_env)
    out, status = Open3.capture2e(env, RbConfig.ruby, "-I", LIB, "-e", script, chdir: APP)
    assert status.success?, out
    out
  end

  def test_requests_reach_rails_or_cybertrain
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.initialize!
      Rails.application.eager_load!
      require "rack/mock"
      app = Rails.application
      rails = Rack::MockRequest.new(app).get("/hello", "HTTP_HOST" => "rails.example")
      ctrain = Rack::MockRequest.new(app).get("/ctrain/articles?page=2", "HTTP_HOST" => "rails.example")
      puts rails.body
      puts ctrain.status
      puts ctrain.body
      puts app.routes.url_helpers.ctrain_path
      puts Cybertrain::Rails.config.server_env["CYBERTRAIN_ALLOWED_HOSTS"]
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal "hello from rails", lines[0]
    assert_equal "200", lines[1]
    seen = JSON.parse(lines[2])
    assert_equal "/ctrain/articles", seen["path"]
    assert_equal "page=2", seen["query"]
    assert_equal "rails.example", seen["headers"]["host"]
    assert_equal "/ctrain", lines[3]
    assert_includes lines[4].split(","), "rails.example"
  end

  def test_rake_tasks_run_the_cli_in_the_application
    run_in_app(<<~RUBY)
      require "./config/application"
      require "rake"
      Rails.application.load_tasks
      Rake::Task["ctrain:build"].invoke
      Rake::Task["ctrain:test"].invoke
      Rake::Task["ctrain:migrate"].invoke
      Rake::Task["assets:precompile"].invoke
    RUBY
    ctrain = File.realpath(File.join(APP, "app/ctrain"))
    # assets:precompile builds nothing unless build_on_precompile is set.
    assert_equal ["#{ctrain} build", "#{ctrain} test", "#{ctrain} db migrate"], File.readlines(@log, chomp: true)
  end

  def test_build_on_precompile
    run_in_app(<<~RUBY)
      require "./config/application"
      require "rake"
      Rails.application.config.cybertrain.build_on_precompile = true
      Rails.application.load_tasks
      Rake::Task["assets:precompile"].invoke
    RUBY
    assert_equal ["#{File.realpath(File.join(APP, "app/ctrain"))} build"], File.readlines(@log, chomp: true)
  end

  def test_shared_database_reaches_the_server_and_the_tasks
    db = File.join(@dir, "development.sqlite3")
    out = run_in_app(<<~RUBY, "SHARE_DB" => "primary")
      require "./config/application"
      require "rake"
      Rails.application.initialize!
      Rails.application.load_tasks
      puts Cybertrain::Rails.config.server_env["CYBERTRAIN_DATABASE"]
      puts ActiveRecord::SchemaDumper.ignore_tables.include?(Cybertrain::Rails::Database::FRAMEWORK_TABLES)
      Rake::Task["ctrain:migrate"].invoke
      Rake::Task["ctrain:schema"].invoke
      Rake::Task["db:migrate"].invoke
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal db, lines[0]
    assert_equal "true", lines[1]
    ctrain = File.realpath(File.join(APP, "app/ctrain"))
    # db:migrate is followed by ctrain:schema, in development.
    assert_equal ["#{ctrain} db migrate db=#{db}", "#{ctrain} db schema db=#{db}", "#{ctrain} db schema db=#{db}"],
                 File.readlines(@log, chomp: true)
  end

  def test_without_a_shared_database_nothing_changes
    out = run_in_app(<<~RUBY)
      require "./config/application"
      require "rake"
      Rails.application.initialize!
      Rails.application.load_tasks
      p Cybertrain::Rails.config.server_env.key?("CYBERTRAIN_DATABASE")
      p ActiveRecord::SchemaDumper.ignore_tables.include?(Cybertrain::Rails::Database::FRAMEWORK_TABLES)
      Rake::Task["db:migrate"].invoke
      begin
        Rake::Task["ctrain:schema"].invoke
      rescue SystemExit => e
        puts "exit \#{e.status}"
      end
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal %w[false false], lines.first(2)
    assert_includes lines, "[cybertrain] ctrain:schema needs a shared database: set config.cybertrain.database = :primary"
    assert_equal "exit 1", lines.last
    refute File.exist?(@log)
  end

  def test_an_unknown_database_name_is_reported
    out = run_in_app(<<~RUBY, "SHARE_DB" => "animals")
      require "./config/application"
      Rails.application.initialize!
      begin
        Cybertrain::Rails.config.server_env
      rescue Cybertrain::Rails::Error => e
        puts e.message
      end
    RUBY
    assert_match(/database.yml has no database of that name for development/, out)
  end
end
