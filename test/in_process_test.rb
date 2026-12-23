require_relative "test_helper"
require "fileutils"
require "open3"
require "sqlite3"
require "tmpdir"

# config.cybertrain.spec_mode = :inprocess. The setting itself needs nothing;
# the rest boots Rails (test/fixtures/in_process) beside a real cybertrain
# application (a copy of the framework's examples/blog), in child processes.
# That needs the framework and its spinel packages, named by the variable the
# mode itself reads, and is skipped without it:
#
#   CYBERTRAIN_LOAD_PATH=/src/CyberTrain:/src/spinel-http:/src/spinel-mysql:/src/spinel-telemetry \
#     bundle exec ruby -Itest test/in_process_test.rb
class SpecModeTest < Minitest::Test
  def setup
    @before = ENV.fetch("CYBERTRAIN_SPEC", nil)
    ENV.delete("CYBERTRAIN_SPEC")
    @config = Cybertrain::Rails::Configuration.new
  end

  def teardown
    ENV["CYBERTRAIN_SPEC"] = @before
  end

  def test_server_is_the_default
    assert_equal :server, @config.spec_mode
  end

  def test_the_setting_takes_the_two_modes_only
    @config.spec_mode = "inprocess"
    assert_equal :inprocess, @config.spec_mode
    error = assert_raises(Cybertrain::Rails::Error) { @config.spec_mode = :in_process }
    assert_match(/spec_mode takes :server or :inprocess, not :in_process/, error.message)
    assert_equal :inprocess, @config.spec_mode
  end

  def test_the_variable_wins
    @config.spec_mode = :inprocess
    ENV["CYBERTRAIN_SPEC"] = "server"
    assert_equal :server, @config.spec_mode
    ENV["CYBERTRAIN_SPEC"] = ""
    assert_equal :inprocess, @config.spec_mode
    ENV["CYBERTRAIN_SPEC"] = "rails"
    error = assert_raises(Cybertrain::Rails::Error) { @config.spec_mode }
    assert_match(/CYBERTRAIN_SPEC takes server or inprocess, not "rails"/, error.message)
  end

  def test_only_the_test_environment_with_its_routes_on_is_in_process
    enabled = ->(env) { with_config(env) { Cybertrain::Rails::InProcess.enabled? } }
    assert enabled.call("test")
    refute enabled.call("development")
    @config.routes_enabled = false
    refute enabled.call("test")
  end

  def test_the_load_path_is_the_setting_then_the_variable_then_spin
    before = ENV.fetch("CYBERTRAIN_LOAD_PATH", nil)
    Dir.mktmpdir do |dir|
      cli = File.join(dir, "cli")
      File.write(cli, "#!/bin/sh\necho 'a note' >&2\n[ \"$*\" = 'spin flags' ] || exit 1\n" \
                      "echo \"--strict-require -I #{dir}/a b -I #{dir}/c -I $(pwd)\"\n")
      File.chmod(0o755, cli)
      %w[one two app].each { |name| Dir.mkdir(File.join(dir, name)) }
      Dir.mkdir(File.join(dir, "a b"))
      Dir.mkdir(File.join(dir, "c"))
      @config.root = File.join(dir, "app")
      @config.cli = cli
      ENV["CYBERTRAIN_LOAD_PATH"] = ["#{dir}/one", "#{dir}/two"].join(File::PATH_SEPARATOR)
      assert_equal ["#{dir}/one", "#{dir}/two"], load_path
      @config.spec_load_path = ["#{dir}/two"]
      assert_equal ["#{dir}/two"], load_path
      @config.spec_load_path = nil
      ENV.delete("CYBERTRAIN_LOAD_PATH")
      # The application is not a package of its own.
      assert_equal ["#{dir}/a b", "#{dir}/c"], load_path
      @config.cli = File.join(dir, "missing")
      error = assert_raises(Cybertrain::Rails::InProcess::Error) { load_path }
      assert_match(/CYBERTRAIN_LOAD_PATH/, error.message)
      @config.spec_load_path = ["#{dir}/gone"]
      error = assert_raises(Cybertrain::Rails::InProcess::Error) { load_path }
      assert_match(%r{/gone is not a directory}, error.message)
    end
  ensure
    ENV["CYBERTRAIN_LOAD_PATH"] = before
  end

  private

  def load_path
    with_config("test") { Cybertrain::Rails::InProcess.load_path }
  end

  def with_config(env)
    @config.spec_mode = :inprocess
    @config.define_singleton_method(:rails_env) { env }
    Cybertrain::Rails.config = @config
    yield
  ensure
    Cybertrain::Rails.reset!
  end
end

class InProcessTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)
  FIXTURES = File.expand_path("fixtures/in_process", __dir__)
  FRAMEWORK = ENV.fetch("CYBERTRAIN_LOAD_PATH", "").split(File::PATH_SEPARATOR)
                 .find { |dir| File.file?(File.join(dir, "cybertrain/preview/embedded.rb")) }
  ACTIONS = %w[echo crumbs away nothing cached binary streamed events boom missing].freeze

  # The two applications, made once: what a test changes, it changes in a
  # copy (fresh_app).
  def self.app
    @app ||= begin
      dir = Dir.mktmpdir("cybertrain-rails-in-process")
      Minitest.after_run { FileUtils.rm_rf(dir) }
      build(File.join(File.realpath(dir), "app"))
    end
  end

  def self.build(dir)
    FileUtils.cp_r(File.join(FIXTURES, "rails"), dir)
    root = File.join(dir, "app/ctrain")
    FileUtils.cp_r(File.join(FRAMEWORK, "examples/blog"), root)
    FileUtils.cp_r(File.join(FIXTURES, "ctrain/."), root)
    routes = File.join(root, "config/routes.rb")
    lines = ACTIONS.product(%w[get post delete]).map do |name, verb|
      "  #{verb} \"/exchange/#{name}\", to: \"exchange##{name}\"\n"
    end
    lines << "  get \"/items\", to: \"items#index\"\n"
    lines << "  get \"/plain/echo\", to: \"exchange#crumbs\"\n"
    File.write(routes, File.read(routes).sub("Cybertrain::Routes.draw do\n") { |line| line + lines.join })
    FileUtils.mkdir_p(File.join(dir, "storage"))
    dir
  end

  def setup
    return if FRAMEWORK

    skip "needs the cybertrain framework: set CYBERTRAIN_LOAD_PATH to its directory and those of its " \
         "spinel-* packages (see the top of #{__FILE__})"
  end

  # Boots Rails in a child and runs script there, with `get` and `out`.
  # Returns what it put in `out` and the child's stdout and stderr.
  def boot(script = "", app: self.class.app, **env)
    program = <<~RUBY
      # encoding: utf-8
      require "json"
      out = {}
      begin
        require "./config/application"
        Rails.application.initialize!
        require "action_dispatch/testing/integration"
        def session = (@session ||= ActionDispatch::Integration::Session.new(Rails.application))
        def get(...) = session.get(...).then { session.response }
        def post(...) = session.post(...).then { session.response }
        #{script}
      rescue Cybertrain::Rails::Error => e
        out["error"] = e.message
      end
      File.write(ENV.fetch("OUT"), JSON.generate(out))
    RUBY
    Dir.mktmpdir do |dir|
      result = File.join(dir, "out.json")
      variables = { "RAILS_ENV" => "test", "OUT" => result, "CYBERTRAIN_SPEC" => nil, "CYBERTRAIN_ROUTES" => nil,
                    "CYBERTRAIN_ENV" => nil, "DATABASE_URL" => nil }.merge(env)
      printed, status = Open3.capture2e(variables, RbConfig.ruby, "-I", LIB, "-e", program, chdir: app)
      assert status.success?, printed
      return [JSON.parse(File.read(result, encoding: "UTF-8")), printed]
    end
  end

  def fresh_app
    Dir.mktmpdir do |dir|
      copy = File.join(File.realpath(dir), "app")
      FileUtils.cp_r(self.class.app, copy)
      yield copy
    end
  end

  CLASSES = <<~RUBY.freeze
    names = %w[Article Comment ArticlesController Admin::ArticlesController HTMLReport]
    out["rails"] = names.select { |name| Object.const_get(name).const_defined?(:RAILS) }
    out["article"] = Article.superclass.to_s
    out["title"] = HTMLReport.title
    # Stay Rails', the ones inside a CyberTrain class and module too.
    out["stay"] = [Legacy.superclass.superclass, ApplicationController.superclass, Admin::ReportsController.superclass].map(&:to_s)
    out["inside"] = [Article::Slugger.slug("A b"), Billing::Tax::RATE, Billing.total]
    out["authentication"] = ApplicationController.include?(Authentication)
    out["pages"] = [get("/rails").body, get("/admin/reports").body, get("/articles").status]
    out["pwd"] = Dir.pwd == Rails.root.to_s
  RUBY

  LEFTOVERS = %w[
    app/controllers/admin/articles_controller.rb app/controllers/articles_controller.rb app/models/article.rb
    app/models/comment.rb app/models/html_report.rb
  ].freeze

  { "eager_load" => "1", "autoload" => "0" }.each do |name, eager|
    define_method("test_leftovers_are_ignored_with_#{name}") do
      seen, printed = boot(CLASSES, "EAGER" => eager)
      assert_nil seen["error"]
      assert_equal [], seen["rails"]
      assert_equal "Cybertrain::Model", seen["article"]
      assert_equal "cybertrain", seen["title"]
      assert_equal %w[ActiveRecord::Base ActionController::Base ApplicationController], seen["stay"]
      assert_equal ["a-b", 10, 3], seen["inside"]
      assert_equal true, seen["authentication"]
      assert_equal ["rails rails 1 day Tokyo %Y-%m-%d", "rails admin", 200], seen["pages"]
      assert_equal true, seen["pwd"]
      listed = printed.lines.grep(/\A\[cybertrain\] not loaded/).map { |line| line[/: (\S+)/, 1] }
      assert_equal LEFTOVERS, listed.sort
    end
  end

  def test_a_reload_brings_no_leftover_back
    seen, = boot(<<~RUBY, "RELOAD" => "1")
      before = [Article, Legacy].map(&:object_id)
      Rails.application.reloader.reload!
      out["same"] = [Article, Legacy].map(&:object_id).zip(before).map { |now, was| now == was }
      out["article"] = Article.superclass.to_s
      out["page"] = get("/articles").status
    RUBY
    assert_equal [[true, false], "Cybertrain::Model", 200], seen.values_at("same", "article", "page")
  end

  def test_a_class_the_application_never_loads_is_an_error
    fresh_app do |app|
      File.write(File.join(app, "app/ctrain/lib/legacy.rb"), "class Legacy\nend\n")
      seen, = boot("", app: app)
      assert_match(%r{app/models/legacy\.rb is not loaded.*nothing in the cybertrain application loads}, seen["error"])
    end
  end

  def test_a_module_both_have_is_cybertrains_unless_kept
    _seen, printed = boot("", "KEEP" => "")
    assert_match(%r{not loaded.*: app/controllers/concerns/authentication\.rb}, printed)
  end

  # `class Order; class Line` in a file of another name is where Order is
  # defined; a module there is only a namespace.
  def test_a_class_around_another_is_the_applications
    fresh_app do |app|
      File.write(File.join(app, "app/ctrain/app/models/zz_orders.rb"), "class Order\n  class Line\n  end\nend\n")
      File.write(File.join(app, "app/models/order.rb"), "class Order < ApplicationRecord\nend\n")
      seen, printed = boot('out["order"] = Order.superclass.to_s', app: app)
      assert_nil seen["error"], printed
      assert_equal "Object", seen["order"]
      assert_match(%r{not loaded.*: app/models/order\.rb}, printed)
    end
  end

  # ArticlesController's other actions are still Rails'.
  def test_a_rails_route_to_a_controller_that_moved
    script = <<~'RUBY'
      begin
        response = get("/old/articles")
        out["answer"] = [response.status, response.body]
      rescue Cybertrain::Rails::InProcess::Error => e
        out["raised"] = e.message
      end
      out["moved"] = get("/articles").status
    RUBY
    seen, printed = boot(script)
    assert_match(%r{GET /old/articles.*to ArticlesController.*app/controllers/articles_controller\.rb is not loaded}, seen["raised"])
    assert_match(/name ArticlesController in config\.cybertrain\.spec_keep_rails/, seen["raised"])
    assert_equal 200, seen["moved"]
    assert_match(/^\[cybertrain\].*still uses one of these.*spec_keep_rails/, printed)

    seen, printed = boot(script, "SHOW_EXCEPTIONS" => "all")
    assert_equal 500, seen["answer"][0]
    assert_match(/name ArticlesController in config\.cybertrain\.spec_keep_rails/, printed)

    # The Rails side of a comparison goes the same way.
    seen, = boot(<<~RUBY)
      Cybertrain::Rails.config.routes_enabled = false
      out["raised"] = (get("/old/articles").status rescue $!.message)
    RUBY
    assert_match(/spec_keep_rails/, seen["raised"])

    seen, = boot(script, "KEEP" => "Authentication ArticlesController")
    assert_equal [200, "rails articles"], seen["answer"]
    assert_equal 200, seen["moved"]
  end

  # The place is in the message; only a clash of names is called one.
  def test_a_load_that_fails_names_the_line
    { "class Broken\n  LIMIT = Integer(nil)\nend\n" => "convert nil into Integer",
      "class Broken\n  belongs = Oops\nend\n" => "uninitialized constant Broken::Oops" }.each do |source, message|
      fresh_app do |app|
        File.write(File.join(app, "app/ctrain/app/models/broken.rb"), source)
        seen, = boot("", app: app)
        assert_includes seen["error"], message
        assert_match(%r{at app/ctrain/app/models/broken\.rb:2}, seen["error"])
        refute_match(/spec_keep_rails/, seen["error"])
      end
    end
    fresh_app do |app|
      File.write(File.join(app, "app/ctrain/app/models/logger.rb"), "class Logger < Cybertrain::Model\nend\n")
      seen, = boot("", app: app)
      assert_match(/superclass mismatch for class Logger.*spec_keep_rails/m, seen["error"])
    end
  end

  def test_a_leftover_loaded_before_is_an_error
    seen, = boot("", "LOAD_EARLY" => "1")
    assert_match(%r{app/models/comment\.rb was loaded .*Comment}, seen["error"])
    assert_match(/spec_keep_rails/, seen["error"])
  end

  def test_the_server_mode_and_routes_off_load_nothing
    script = <<~RUBY
      out["loaded"] = defined?(Cybertrain::Application) ? true : false
      out["rails"] = Article::RAILS
      out["articles"] = (get("/articles").body[/\\Arails/] rescue $!.class.name)
    RUBY
    port = CybertrainRailsTest.free_port.to_s
    seen, printed = boot(script, "SERVER_MODE" => "1", "CTRAIN_PORT" => port)
    assert_equal [false, true, nil], seen.values_at("loaded", "rails", "articles")
    refute_match(/not loaded/, printed)
    seen, = boot(script, "CYBERTRAIN_SPEC" => "server", "CTRAIN_PORT" => port)
    assert_equal [false, true], seen.values_at("loaded", "rails")
    seen, = boot(script, "CYBERTRAIN_ROUTES" => "off")
    assert_equal [false, true, "rails"], seen.values_at("loaded", "rails", "articles")
  end

  def test_requests_round_trip
    seen, = boot(<<~'RUBY')
      log = StringIO.new
      ActiveSupport::LogSubscriber.logger = Logger.new(log)
      lines = ->(response) { response.body.force_encoding("UTF-8").lines(chomp: true).to_h { |line| line.split("=", 2) } }
      out["get"] = lines.call(get("/exchange/echo?text=%E8%A8%98&uid=5", headers: { "X-Custom" => "c", "X-User-Id" => "1" }))
      out["post"] = lines.call(post("/exchange/echo", params: { text: "記事" }))
      file = Rack::Test::UploadedFile.new(StringIO.new("\x00\xFF".b), "image/png", original_filename: "x.png")
      out["multipart"] = lines.call(post("/exchange/echo", params: { text: "記事", file: file }))
      session.delete("/exchange/echo", params: { text: "gone" })
      out["delete"] = lines.call(session.response)
      # Rails read the body for a parameter first (forward_headers does), and may again.
      # Without a type, a form's, as Net::HTTP sends it.
      raw = Rack::MockRequest.env_for("/exchange/echo", method: "POST", input: "text=raw")
      raw.delete("CONTENT_TYPE")
      raw["rack.input"].read
      status, _, body = Rails.application.call(raw)
      text = +""
      body.each { |chunk| text << chunk }
      out["raw"] = [status, text[/^text=(.*)$/, 1], text[/^accept=(.*)$/, 1]]

      crumbs = get("/exchange/crumbs")
      out["cookies"] = Array(crumbs.headers["set-cookie"]).join("\n").scan(/^(\w+)=(\d)/)
      out["headers"] = %w[x-frame-options referrer-policy content-type etag].to_h { |name| [name, crumbs.headers[name]] }
      out["request_ids"] = crumbs.headers["x-request-id"].to_s.size
      out["jar"] = lines.call(get("/exchange/echo"))["cookie"]
      out["etag"] = get("/plain/echo").headers["etag"]
      out["not_modified"] = get("/plain/echo", headers: { "If-None-Match" => out["etag"] }).status

      away = get("/exchange/away")
      out["away"] = [away.status, away.headers["location"]]
      session.head("/exchange/echo")
      out["head"] = [session.response.status, session.response.body, session.response.headers["content-length"].to_i > 100]
      out["empty"] = %w[nothing cached].map { |name| get("/exchange/#{name}").then { |r| [r.status, r.body] } }
      out["binary"] = get("/exchange/binary").body.unpack1("H*")
      streamed = get("/exchange/streamed")
      out["streamed"] = [streamed.media_type, streamed.body]
      out["missing"] = get("/exchange/missing").then { |r| [r.status, r.media_type] }
      out["json"] = [get("/articles.json").then { |r| [r.status, r.media_type, r.body] }, get("/articlesx").status]
      out["strip"] = get("/api/v2/items").body
      out["html"] = get("/articles").body.include?("<html")
      out["now"] = Time.now.to_i
      out["log"] = log.string[/Proxied GET .*/]
      require "active_support/testing/time_helpers"
      extend ActiveSupport::Testing::TimeHelpers
      travel_to(Time.utc(2030, 1, 1)) { out["travelled"] = lines.call(get("/exchange/echo"))["time"] }
    RUBY
    assert_nil seen["error"]
    got = seen["get"]
    assert_equal ["GET", "/exchange/echo", "text=%E8%A8%98&uid=5", "記"], got.values_at("method", "path", "query", "text")
    assert_equal ["www.example.com", "5", "c", "127.0.0.1", "http"],
                 got.values_at("host", "x-user-id", "x-custom", "x-forwarded-for", "x-forwarded-proto")
    assert_equal ["127.0.0.1", "127.0.0.1", "from config.env", "signed"], got.values_at("client_ip", "peer", "probe", "session")
    assert_in_delta seen["now"], got["time"].to_i, 60
    assert_equal ["POST", "記事", "23"], seen["post"].values_at("method", "text", "body")
    assert_equal ["記事", ""], [seen["multipart"]["text"], seen["multipart"]["query"]]
    assert_equal %w[DELETE gone], seen["delete"].values_at("method", "text")
    assert_equal [200, "raw", "*/*"], seen["raw"]
    assert_equal [%w[first 1], %w[second 2]], seen["cookies"]
    # The application's own header stays; Rails' defaults fill the rest;
    # no ETag, as when the body comes from the server.
    assert_equal ["DENY", "strict-origin-when-cross-origin", "text/plain; charset=utf-8", nil], seen["headers"].values
    assert_equal 36, seen["request_ids"]
    assert_match(/first=1; second=2/, seen["jar"])
    assert_match(/\AW\//, seen["etag"])
    assert_equal 304, seen["not_modified"]
    assert_equal 303, seen["away"][0]
    assert_match(%r{/articles\z}, seen["away"][1])
    assert_equal [200, "", true], seen["head"]
    assert_equal [[204, ""], [304, ""]], seen["empty"]
    assert_equal "0001ff80fe00", seen["binary"]
    assert_equal ["text/csv", "a,b\n1,2\n"], seen["streamed"]
    assert_equal [400, "text/plain"], seen["missing"]
    assert_equal [[200, "application/json", "[]"], 404], seen["json"]
    assert_equal "items at /items", seen["strip"]
    assert_equal true, seen["html"]
    assert_equal Time.utc(2030, 1, 1).to_i.to_s, seen["travelled"]
    assert_match(%r{\AProxied GET /exchange/echo\S* to cybertrain in process -> 200 OK in}, seen["log"])
  end

  # As in the server's environment.
  def test_config_env_wins_over_the_process
    seen, = boot(<<~'RUBY', "PROBE" => "from the shell")
      out["probe"] = [get("/exchange/echo").body[/^probe=(.*)$/, 1], ENV["PROBE"]]
    RUBY
    assert_equal ["from config.env"] * 2, seen["probe"]
  end

  # As a Rails controller's: raised into the spec, unless the application
  # renders every exception, where the answer is the test server's 500.
  def test_an_application_error
    script = <<~'RUBY'
      begin
        response = get("/exchange/boom")
        out["answer"] = [response.status, response.body, response.headers["x-request-id"].to_s.size]
      rescue RuntimeError => e
        out["raised"] = [e.message, e.backtrace.first]
      end
    RUBY
    %w[rescuable none].each do |setting|
      seen, = boot(script, "SHOW_EXCEPTIONS" => setting)
      assert_equal "boom in the application", seen["raised"][0]
      assert_match(%r{app/controllers/exchange_controller\.rb:\d+}, seen["raised"][1])
    end
    seen, printed = boot(script, "SHOW_EXCEPTIONS" => "all")
    assert_equal [500, "Internal Server Error", 36], seen["answer"]
    assert_match(%r{GET /exchange/boom.*500}, printed)
    assert_match(%r{exchange_controller\.rb:\d+.*boom in the application}, printed)
  end

  def test_streams_and_websockets_name_the_server_mode
    seen, = boot(<<~RUBY)
      begin
        get("/exchange/events")
      rescue Cybertrain::Rails::InProcess::Error => e
        out["events"] = e.message
      end
      begin
        get("/exchange/echo", headers: { "Connection" => "Upgrade", "Upgrade" => "websocket" })
      rescue Cybertrain::Rails::InProcess::Error => e
        out["websocket"] = e.message
      end
    RUBY
    assert_match(%r{/exchange/events.*event stream.*CYBERTRAIN_SPEC=server}, seen["events"])
    assert_match(%r{/exchange/echo.*WebSocket.*CYBERTRAIN_SPEC=server}, seen["websocket"])
    # Rails renders this one: stderr says why.
    seen, printed = boot('out["status"] = get("/exchange/events").status', "SHOW_EXCEPTIONS" => "all")
    assert_equal 500, seen["status"]
    assert_match(%r{^\[cybertrain\] .*/exchange/events.*CYBERTRAIN_SPEC=server}, printed)
  end

  def test_the_test_helper_starts_no_server_and_cleans_cybertrains_own_database
    seen, printed = boot(<<~RUBY, "FAKE_CLI" => "/nonexistent")
      require "cybertrain/rails/test_help"
      helper = Cybertrain::Rails::TestHelper
      helper.start_server
      Article.create!(title: "A title", body: "a body long enough")
      out["before"] = Article.count
      threads = 3.times.map { Thread.new { Rails.application.call(Rack::MockRequest.env_for("/articles.json"))[0] } }
      out["threads"] = threads.map(&:value)
      helper.server_unreachable do
        out["down"] = (get("/articles").status rescue $!.class.name)
      end
      out["up"] = get("/articles").status
      out["mismatches"] = helper.header_mismatches(ignore: %w[vary]) { get("/articles") }.size > 0
      helper.after_test
      out["after"] = Article.count
      out["database"] = Cybertrain.config.database_path
      out["env"] = ENV.key?("CYBERTRAIN_DATABASE")
    RUBY
    assert_nil seen["error"], printed
    assert_equal [1, 0], seen.values_at("before", "after")
    assert_equal [200, 200, 200], seen["threads"]
    assert_equal 502, seen["down"]
    assert_equal 200, seen["up"]
    assert_equal true, seen["mismatches"]
    assert_equal File.join(self.class.app, "app/ctrain/storage/test.sqlite3"), seen["database"]
    assert_equal false, seen["env"]
  end

  # Processes that run at the same time each have a database of their own.
  def test_a_parallel_process_has_its_own_database
    seen, = boot(<<~RUBY, "TEST_ENV_NUMBER" => "2")
      get("/articles")
      out["database"] = Cybertrain.config.database_path
    RUBY
    assert_equal File.join(self.class.app, "app/ctrain/storage/test-2.sqlite3"), seen["database"]
  end

  def test_a_shared_database_is_rails_own
    fresh_app do |app|
      path = File.join(app, "storage/rails_test.sqlite3")
      # A db/schema.rb, which notes the environment as db:test:prepare does.
      seen, printed = boot(<<~RUBY, "SHARE_DB" => "1", "DB_PATH" => path, app: app)
        ActiveRecord::Schema.define(version: 1) do
          create_table(:articles) do |t|
            t.string :title
            t.text :body
            t.string :cover_key, :cover_filename, :cover_content_type, :cover_checksum, null: false, default: ""
            t.integer :cover_byte_size, null: false, default: 0
            t.timestamps
          end
          create_table(:comments) { |t| t.string(:commenter); t.text(:body); t.integer(:article_id); t.timestamps }
        end
        Legacy.create!(title: "From Rails", body: "a body long enough")
        out["seen"] = get("/articles.json").body
        out["database"] = Cybertrain.config.database_path
        require "cybertrain/rails/test_help"
        Cybertrain::Rails::TestHelper.after_test
        out["after"] = [Article.count, Legacy.count]
      RUBY
      assert_nil seen["error"], printed
      assert_match(/From Rails/, seen["seen"])
      assert_equal path, seen["database"]
      assert_equal [0, 0], seen["after"]
    end
  end

  # Rails' parallel workers connect to a database of their own.
  def test_a_shared_database_follows_the_connection
    fresh_app do |app|
      path = File.join(app, "storage/rails_test.sqlite3")
      SQLite3::Database.new("#{path}-1").close
      seen, printed = boot(<<~RUBY, "SHARE_DB" => "1", "DB_PATH" => path, app: app)
        db = ActiveRecord::Base.connection_db_config
        hash = db.configuration_hash.merge(database: ENV["DB_PATH"] + "-1")
        ActiveRecord::Base.establish_connection(ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", hash))
        ActiveRecord::Schema.define(version: 1) { create_table(:things) }
        Cybertrain::Rails::InProcess.boot!
        out["database"] = Cybertrain.config.database_path
      RUBY
      assert_nil seen["error"], printed
      assert_equal "#{path}-1", seen["database"]
    end
  end

  def test_a_missing_shared_database_is_an_error
    fresh_app do |app|
      seen, = boot("Cybertrain::Rails::InProcess.boot!",
                   "SHARE_DB" => "1", "DB_PATH" => File.join(app, "storage/none.sqlite3"), app: app)
      assert_match(/none\.sqlite3 does not exist/, seen["error"])
    end
  end

  # After each test it is emptied, so it must say that it is a test one.
  def test_a_shared_database_that_is_no_test_database_is_an_error
    script = <<~RUBY
      ActiveRecord::Base.connection.create_table(:things)
      %s
      ActiveRecord::Base.connection.execute("INSERT INTO things DEFAULT VALUES")
      2.times { out["raised"] = (get("/articles").status rescue [$!.class.name, $!.message]) }
      out["rows"] = ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM things")
    RUBY
    noted = "ActiveRecord::Schema.define(version: 1) {}\n" \
            "ActiveRecord::Base.connection.execute(\"UPDATE ar_internal_metadata SET value = 'development' " \
            "WHERE key = 'environment'\")"
    { "" => "does not say that it is a test database", noted => "is Rails' development database" }.each do |setup, why|
      fresh_app do |app|
        path = File.join(app, "storage/rails_test.sqlite3")
        seen, printed = boot(format(script, setup), "SHARE_DB" => "1", "DB_PATH" => path, app: app)
        assert_nil seen["error"], printed
        name, message = seen["raised"]
        assert_equal "Cybertrain::Rails::InProcess::Error", name
        assert_match(/\Aconfig\.cybertrain\.database .*#{Regexp.escape("#{path} #{why}")}.*db:test:prepare/, message)
        assert_equal 1, seen["rows"]
      end
    end
  end

  def test_stale_generated_files_are_written_again
    fresh_app do |app|
      routes = File.join(app, "app/ctrain/gen/routes.rb")
      File.write(routes, "raise \"stale\"\n")
      seen, printed = boot('out["status"] = get("/exchange/echo").status', app: app)
      assert_nil seen["error"], printed
      assert_equal 200, seen["status"]
      refute_match(/stale/, File.read(routes))
      File.write(File.join(app, "app/ctrain/config/routes.rb"), "raise \"no routes\"\n")
      seen, = boot("", app: app)
      assert_match(/bin\/gen\.rb failed.*no routes/m, seen["error"])
    end
  end

  def test_an_application_without_the_loader_is_an_error
    Dir.mktmpdir do |dir|
      seen, = boot("", "CYBERTRAIN_LOAD_PATH" => dir)
      assert_match(%r{no cybertrain/preview/embedded}, seen["error"])
    end
  end
end
