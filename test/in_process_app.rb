require "fileutils"
require "json"
require "open3"
require "tmpdir"

module CybertrainRailsTest
  # The Rails application of test/fixtures/in_process with a copy of the
  # framework's examples/blog (and fixtures/in_process/ctrain over it) as its
  # app/ctrain: what the tests of config.cybertrain.spec_mode = :inprocess
  # run. It needs the framework, named by the variable the mode itself reads.
  module InProcessApp
    FIXTURES = File.expand_path("fixtures/in_process", __dir__)
    FRAMEWORK = ENV.fetch("CYBERTRAIN_LOAD_PATH", "").split(File::PATH_SEPARATOR)
                   .find { |dir| File.file?(File.join(dir, "cybertrain/preview/embedded.rb")) }
    MISSING = "needs the cybertrain framework: set CYBERTRAIN_LOAD_PATH to its directory and those of its " \
              "spinel-* packages (see the top of test/in_process_test.rb)".freeze
    # For test/rspec_inprocess_test.rb: an application with specs.
    SPECS = File.expand_path("fixtures/rspec_inprocess", __dir__)
    SPEC_ROUTES = <<~RUBY.freeze
      get "/notices/closed", to: "notices#closed_page"
      get "/notices/fresh", to: "notices#fresh"
      post "/notices/demand", to: "notices#demand"
      get "/notices/mailed", to: "notices#mailed"
      get "/notices/absent", to: "notices#absent"
      get "/notices/taken", to: "exchange#echo"
      get "/notices/taken", to: "notices#taken"
      resources :notices, only: [:index, :show, :create, :update, :destroy]
    RUBY
    SPEC_TABLES = <<~RUBY.freeze
      s.create_table "products" do |t|
        t.string "name"
        t.string "status"
        t.integer "quantity"
        t.integer "article_id"
        t.datetime "created_at", null: false
        t.datetime "updated_at", null: false
      end
      s.create_table "labels" do |t|
        t.string "text"
        t.integer "product_id", null: false
        t.datetime "created_at", null: false
        t.datetime "updated_at", null: false
      end
      s.add_foreign_key "labels", "products", column: "product_id"
    RUBY
    ACTIONS = %w[echo crumbs away nothing cached binary streamed events boom missing].freeze

    # Made once: what a test changes, it changes in a copy.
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

    # The same with fixtures/rspec_inprocess over it, and its routes and
    # tables.
    def self.build_with_specs(dir)
      build(dir)
      FileUtils.cp_r(File.join(SPECS, "."), dir)
      add(File.join(dir, "app/ctrain/config/routes.rb"), "Cybertrain::Routes.draw do\n", SPEC_ROUTES)
      add(File.join(dir, "app/ctrain/db/schema.rb"), /^Cybertrain::Schema\.define\(.*\n/, SPEC_TABLES)
      File.write(File.join(dir, "app/ctrain/config/app.rb"),
                 "Cybertrain.configure { |c| c.csrf = true if ENV[\"CSRF\"] == \"1\" }\n", mode: "a")
      dir
    end

    def self.add(file, line, text)
      source = File.read(file)
      raise "#{file} has no #{line.inspect}" unless source.match?(line)

      File.write(file, source.sub(line) { |found| found + text })
    end
    private_class_method :add

    # For the test classes that run the application in a child process.
    module Child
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
          printed, status = Open3.capture2e(variables, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", program, chdir: app)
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
    end
  end
end
