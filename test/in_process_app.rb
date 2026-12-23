require "fileutils"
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
  end
end
