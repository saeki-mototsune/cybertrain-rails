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
    File.write(@cli, "#!/bin/sh\necho \"$(pwd) $*${CYBERTRAIN_DATABASE:+ db=$CYBERTRAIN_DATABASE}${CYBERTRAIN_ENV:+ env=$CYBERTRAIN_ENV}\" >> #{@log}\n")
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

  # A gem listed after this one is set up before config/initializers, which
  # may use it or change what it set.
  def test_the_railtie_leaves_the_order_of_the_boot_alone
    initializers = File.join(@dir, "initializers")
    FileUtils.mkdir_p(initializers)
    File.write(File.join(initializers, "application.rb"), "$order << :config_initializers\n")
    %w[production development test].each do |env|
      out = run_in_app(<<~RUBY, "RAILS_ENV" => env)
        $order = []
        require "./config/application"
        class LaterGem < Rails::Railtie
          initializer("later_gem.setup") { $order << :later_gem }
        end
        Rails.application.config.paths["config/initializers"] << #{initializers.inspect}
        Rails.application.initialize!
        p $order
      RUBY
      assert_equal "[:later_gem, :config_initializers]", out.lines.last.chomp, env
    end
  end

  # A proxied response gets the headers Rails adds to a controller's
  # (config.action_dispatch.default_headers, the application's own
  # included), below what the server sent.
  def test_proxied_responses_get_rails_default_headers
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.config.action_dispatch.default_headers.merge!(
        "Permissions-Policy" => "camera=()", "X-Upstream" => "from rails"
      )
      Rails.application.initialize!
      require "rack/mock"
      app = Rack::MockRequest.new(Rails.application)
      rails = app.get("/hello", "HTTP_HOST" => "rails.example").headers
      ctrain = app.get("/ctrain/x", "HTTP_HOST" => "rails.example").headers
      names = Rails.application.config.action_dispatch.default_headers.keys.map(&:downcase) - ["x-upstream"]
      puts JSON.generate(names.to_h { |n| [n, [rails[n], ctrain[n]]] })
      puts ctrain["x-upstream"]
      Rails.application.config.cybertrain.default_headers = false
      puts app.get("/ctrain/x", "HTTP_HOST" => "rails.example").headers.key?("x-frame-options")
    RUBY
    lines = out.lines.map(&:chomp)
    pairs = JSON.parse(lines[0])
    assert_includes pairs.keys, "x-frame-options"
    assert_equal ["camera=()", "camera=()"], pairs["permissions-policy"]
    pairs.each { |name, (rails, ctrain)| assert_equal rails, ctrain, name }
    pairs.each { |name, (rails, _)| refute_nil rails, name }
    assert_equal "yes", lines[1]
    assert_equal "false", lines[2]
  end

  # A route drawn with etag: true answers as the controller it replaced
  # does, the ETag and the 304 included.
  def test_an_etag_route_matches_the_rails_controller
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.initialize!
      require "rack/mock"
      require "cybertrain/rails/test_help"
      app = Rack::MockRequest.new(Rails.application)
      fetch = -> { app.get("/fixed", "HTTP_HOST" => "rails.example") }
      # Rails' controllers add Vary: Accept, X-Requested-With (the format
      # may come from Accept); a proxied response has what cybertrain sent.
      p Cybertrain::Rails::TestHelper.header_mismatches(&fetch)
      p Cybertrain::Rails::TestHelper.header_mismatches(ignore: ["Vary"], &fetch)
      etag = fetch.call.headers["etag"]
      puts etag
      puts app.get("/fixed", "HTTP_HOST" => "rails.example", "HTTP_IF_NONE_MATCH" => etag).status
      # A route without etag: has none, so the comparison names it.
      p Cybertrain::Rails::TestHelper.header_mismatches(ignore: ["vary"]) { app.get("/both", "HTTP_HOST" => "rails.example") }
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal ['vary: Rails "Accept, X-Requested-With", cybertrain none'].inspect, lines[0]
    assert_equal "[]", lines[1]
    assert_match(/\AW\/"\h{32}"\z/, lines[2])
    assert_equal "304", lines[3]
    assert_match(/etag: Rails [^,]*W\/[^,]*, cybertrain none/, lines[4])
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

  def test_an_unreachable_server_is_a_rails_error
    out = run_in_app(<<~RUBY, "CTRAIN_PORT" => CybertrainRailsTest.free_port.to_s)
      require "./config/application"
      log = StringIO.new
      Rails.application.config.logger = Logger.new(log)
      Rails.application.config.action_dispatch.show_exceptions = :rescuable
      Rails.application.initialize!
      require "rack/mock"
      response = Rack::MockRequest.new(Rails.application).get("/ctrain/x", "HTTP_HOST" => "rails.example")
      puts response.status
      puts log.string
    RUBY
    assert_equal "502", out.lines.first.chomp
    assert_match(/Proxied GET \/ctrain\/x to cybertrain 127\.0\.0\.1:\d+ -> Cybertrain::Rails::BadGateway in/, out)
  end

  def test_on_unreachable_can_pass_to_the_next_rails_route
    out = run_in_app(<<~RUBY, "CTRAIN_PORT" => CybertrainRailsTest.free_port.to_s)
      require "./config/application"
      log = StringIO.new
      Rails.application.config.logger = Logger.new(log)
      Rails.application.config.action_dispatch.show_exceptions = :rescuable
      Rails.application.config.cybertrain.on_unreachable = ->(env, error) { [404, { "x-cascade" => "pass" }, []] }
      Rails.application.initialize!
      require "rack/mock"
      app = Rack::MockRequest.new(Rails.application)
      both = app.get("/both", "HTTP_HOST" => "rails.example")
      puts both.status, both.body
      # No Rails route after this one: Rails' own 404.
      puts app.get("/ctrain/x", "HTTP_HOST" => "rails.example").status
      puts log.string
    RUBY
    assert_equal ["200", "hello from rails", "404"], out.lines.first(3).map(&:chomp)
    assert_match(/Proxied GET \/both to cybertrain 127\.0\.0\.1:\d+ -> Cybertrain::Rails::BadGateway in/, out)
  end

  def test_env_values_may_be_computed_when_the_server_starts
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.config.cybertrain.env = {
        "CYBERTRAIN_SECRET_KEY_BASE" => -> { Rails.application.key_generator.generate_key("cybertrain", 32).unpack1("H*") },
        CYBERTRAIN_LOG_LEVEL: :warn
      }
      Rails.application.initialize!
      env = Cybertrain::Rails.config.server_env
      puts env["CYBERTRAIN_SECRET_KEY_BASE"].length, env["CYBERTRAIN_LOG_LEVEL"]
    RUBY
    assert_equal %w[64 warn], out.lines.map(&:chomp)
  end

  def test_proxied_requests_are_logged
    out = run_in_app(<<~RUBY)
      require "./config/application"
      log = StringIO.new
      Rails.application.config.logger = Logger.new(log)
      Rails.application.initialize!
      require "rack/mock"
      Rack::MockRequest.new(Rails.application).get("/ctrain/articles?page=2", "HTTP_HOST" => "rails.example")
      puts log.string
    RUBY
    assert_match(%r{Proxied GET /ctrain/articles\?page=2 to cybertrain 127\.0\.0\.1:#{@upstream.port} -> 200 OK in [\d.]+ms}, out)
  end

  def test_forward_headers_carry_what_rails_knows
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.config.cybertrain.forward_headers = {
        "X-User-Id" => ->(request) { request.cookie_jar.signed[:user_id] },
        "X-Admin" => ->(request) { nil }
      }
      Rails.application.initialize!
      require "rack/mock"
      jar = ActionDispatch::Request.new(Rails.application.env_config.merge(Rack::MockRequest.env_for("/"))).cookie_jar
      jar.signed[:user_id] = 42
      cookie = "user_id=\#{Rack::Utils.escape(jar[:user_id])}"
      response = Rack::MockRequest.new(Rails.application).get("/ctrain/me", "HTTP_HOST" => "rails.example",
        "HTTP_COOKIE" => cookie, "HTTP_X_USER_ID" => "1", "HTTP_X_ADMIN" => "yes")
      puts response.body
    RUBY
    seen = JSON.parse(out.lines.last)
    assert_equal "42", seen["headers"]["x-user-id"]
    assert_nil seen["headers"]["x-admin"]
  end

  # Reading a session for cybertrain neither starts one nor sets a cookie
  # for a visitor without one, whatever the store.
  STORES = {
    "cookie" => "",
    "cache" => 'Rails.application.config.cache_store = :memory_store; Rails.application.config.session_store :cache_store'
  }.freeze

  STORES.each do |store, setup|
    define_method("test_forward_session_reads_the_#{store}_store") do
      out = run_in_app(<<~RUBY)
        require "./config/application"
        #{setup}
        Rails.application.config.cybertrain.forward_session = ["user_id", { "agent" => ->(request) { request.user_agent } }]
        Rails.application.initialize!
        class HelloController
          def index
            session[:user_id] = 42
            session[:other] = "private"
            render plain: "signed in"
          end
        end
        require "rack/mock"
        app = Rack::MockRequest.new(Rails.application)
        fetch = ->(cookie) { app.get("/ctrain/me", { "HTTP_HOST" => "rails.example", "HTTP_COOKIE" => cookie }.compact) }
        read = lambda do |response|
          text = JSON.parse(response.body)["headers"]["x-cybertrain-rails-session"]
          text && JSON.parse(text.split(".").first.tr("-_", "+/").unpack1("m"))["session"]
        end
        anonymous = fetch.call(nil)
        p read.call(anonymous), anonymous.headers["set-cookie"]
        cookie = Array(app.get("/hello", "HTTP_HOST" => "rails.example").headers["set-cookie"]).join.split(";").first
        p read.call(app.get("/ctrain/me", "HTTP_HOST" => "rails.example", "HTTP_COOKIE" => cookie, "HTTP_USER_AGENT" => "test"))
        again = fetch.call(Array(fetch.call(cookie).headers["set-cookie"]).join.split(";").first || cookie)
        p read.call(again)
      RUBY
      assert_equal ["nil", "nil", { "user_id" => "42", "agent" => "test" }.inspect, { "user_id" => "42" }.inspect],
                   out.lines.map(&:chomp)
    end
  end

  def test_the_forwarded_sessions_key_reaches_the_server_only
    out = run_in_app(<<~RUBY)
      require "./config/application"
      Rails.application.initialize!
      config = Cybertrain::Rails.config
      p config.server_env.key?("CYBERTRAIN_RAILS_SESSION_KEY")
      config.forward_session = ["user_id"]
      key = config.server_env["CYBERTRAIN_RAILS_SESSION_KEY"]
      p key.match?(/\\A\\h{64}\\z/), key == config.forward_session_key, key.include?(Rails.application.secret_key_base)
      p config.cli_env.key?("CYBERTRAIN_RAILS_SESSION_KEY")
      p Cybertrain::Rails.proxy.inspect.include?(key)
    RUBY
    assert_equal %w[false true true false false false], out.lines.map(&:chomp)
  end

  def test_generators_write_the_rails_session_concern_once
    root = File.join(@dir, "ctrain")
    concern = File.join(root, "app/controllers/concerns/rails_session.rb")
    script = <<~RUBY
      require "./config/application"
      Rails.application.initialize!
      Rails.application.config.cybertrain.root = ENV["ROOT"]
      require "rails/generators"
      Rails::Generators.invoke(ENV["NAME"], ENV["ARGS"].split, destination_root: ENV["DEST"])
    RUBY
    env = { "ROOT" => root, "DEST" => File.join(@dir, "app") }
    FileUtils.mkdir_p(File.join(@dir, "app/config"))
    File.write(File.join(@dir, "app/config/routes.rb"), "Rails.application.routes.draw do\nend\n")
    install = env.merge("NAME" => "cybertrain:install", "ARGS" => "--skip-new --skip-database --quiet")

    # No application yet: nothing to write it into.
    run_in_app(script, install)
    refute File.exist?(concern)
    out = run_in_app(script, env.merge("NAME" => "cybertrain:rails_session", "ARGS" => "--quiet"))
    assert_match(/ctrain is missing/, out)

    FileUtils.mkdir_p(root)
    run_in_app(script, install)
    template = File.read(File.join(LIB, "generators/cybertrain/rails_session/templates/rails_session.rb"))
    assert_equal template, File.read(concern)
    # An edited one is kept by install, replaced by its own generator.
    File.write(concern, "# mine\n")
    run_in_app(script, install)
    assert_equal "# mine\n", File.read(concern)
    run_in_app(script, env.merge("NAME" => "cybertrain:rails_session", "ARGS" => "--quiet --force"))
    assert_equal template, File.read(concern)
  end

  def test_test_environment_runs_cybertrain_from_source_in_its_test_environment
    out = run_in_app(<<~RUBY, "RAILS_ENV" => "test")
      require "./config/application"
      require "rake"
      Rails.application.initialize!
      Rails.application.load_tasks
      config = Cybertrain::Rails.config
      p config.server_command
      p config.server_env["CYBERTRAIN_ENV"]
      Rake::Task["ctrain:migrate"].invoke
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal [ENV.fetch("FAKE_CLI", @cli), "server", @upstream.port.to_s].inspect, lines[0]
    assert_equal '"test"', lines[1]
    ctrain = File.realpath(File.join(APP, "app/ctrain"))
    assert_equal ["#{ctrain} db migrate env=test"], File.readlines(@log, chomp: true)
  end

  def test_test_helper_starts_a_test_server_on_a_port_of_its_own
    server = File.join(@dir, "fake_server.rb")
    File.write(server, <<~RUBY)
      require "socket"
      listener = TCPServer.new("127.0.0.1", Integer(ENV.fetch("PORT")))
      loop do
        client = listener.accept
        while (line = client.gets) && line != "\\r\\n"; end
        body = [ENV["PORT"], ENV["CYBERTRAIN_ENV"], ENV["CYBERTRAIN_TEST_CLOCK"]].join(",")
        client.write("HTTP/1.1 200 OK\\r\\ncontent-length: \#{body.bytesize}\\r\\nconnection: close\\r\\n\\r\\n\#{body}")
        client.close
      end
    RUBY
    out = run_in_app(<<~RUBY, "RAILS_ENV" => "test", "FAKE_SERVER" => server)
      require "./config/application"
      Rails.application.config.cybertrain.command = [RbConfig.ruby, ENV["FAKE_SERVER"]]
      Rails.application.initialize!
      require "rails/test_help"
      require "cybertrain/rails/test_help"
      class FlowTest < ActionDispatch::IntegrationTest
        include Cybertrain::Rails::TestHelper
      end
      p FlowTest.use_transactional_tests
      Cybertrain::Rails::TestHelper.start_server
      require "rack/mock"
      response = Rack::MockRequest.new(Rails.application).get("/ctrain/x", "HTTP_HOST" => "rails.example")
      puts response.status
      puts response.body
      puts Cybertrain::Rails.config.port
      p Cybertrain::Rails.config.test_clock
      Minitest::Runnable.runnables.clear
    RUBY
    lines = out.lines.map(&:chomp)
    assert_equal "false", lines[0]
    assert_equal "200", lines[1]
    port = lines[3]
    refute_equal @upstream.port.to_s, port
    # The server runs on the test clock: the proxy sends it a moved Time.now.
    assert_equal "#{port},test,1", lines[2]
    assert_equal "true", lines[4]
    # Without a shared database, cybertrain's own test database is migrated first.
    assert_equal ["#{File.realpath(File.join(APP, "app/ctrain"))} db migrate env=test"], File.readlines(@log, chomp: true)
  end

  def test_scaffold_generator_routes_the_new_resources_to_cybertrain
    dest = File.join(@dir, "app")
    FileUtils.mkdir_p(File.join(dest, "config"))
    File.write(File.join(dest, "config/routes.rb"), "Rails.application.routes.draw do\nend\n")
    File.write(@cli, "#!/bin/sh\necho \"$(pwd) $*\" >> #{@log}\necho '      create  app/models/article.rb'\necho '         route  resources :articles'\n")
    run_in_app(<<~RUBY, "DEST" => dest)
      require "./config/application"
      Rails.application.initialize!
      require "rails/generators"
      Rails::Generators.invoke("cybertrain:scaffold", %w[article title:string --quiet], destination_root: ENV["DEST"])
      Rails::Generators.invoke("cybertrain:scaffold", %w[article title:string --quiet], destination_root: ENV["DEST"])
    RUBY
    routes = File.read(File.join(dest, "config/routes.rb"))
    assert_equal 1, routes.scan('cybertrain "/articles"').size, routes
    ctrain = File.realpath(File.join(APP, "app/ctrain"))
    assert_equal ["#{ctrain} generate scaffold article title:string"] * 2, File.readlines(@log, chomp: true)
  end

  def test_install_generator_adds_the_puma_plugin_line
    dest = File.join(@dir, "app")
    FileUtils.mkdir_p(File.join(dest, "config"))
    File.write(File.join(dest, "config/routes.rb"), "Rails.application.routes.draw do\nend\n")
    File.write(File.join(dest, "config/puma.rb"), "port ENV.fetch(\"PORT\", 3000)\n")
    run_in_app(<<~RUBY, "DEST" => dest)
      require "./config/application"
      Rails.application.initialize!
      # Not the fixture's own app/ctrain, which install would write into.
      Rails.application.config.cybertrain.root = File.join(ENV["DEST"], "app/ctrain")
      require "rails/generators"
      2.times do
        Rails::Generators.invoke("cybertrain:install", %w[--skip-new --skip-database --quiet], destination_root: ENV["DEST"])
      end
    RUBY
    puma = File.read(File.join(dest, "config/puma.rb"))
    assert_equal 1, puma.scan('plugin :cybertrain if ENV["CYBERTRAIN_IN_PUMA"]').size, puma
  end
end
