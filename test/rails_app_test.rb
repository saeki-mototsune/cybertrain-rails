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
    File.write(@cli, "#!/bin/sh\necho \"$(pwd) $*\" >> #{@log}\n")
    File.chmod(0o755, @cli)
    @upstream = CybertrainRailsTest::Upstream.new
  end

  def teardown
    @upstream.shutdown
    FileUtils.rm_rf(@dir)
  end

  def run_in_app(script)
    env = { "FAKE_CLI" => @cli, "CTRAIN_PORT" => @upstream.port.to_s, "RAILS_ENV" => "development" }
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
end
