require "open3"

module Cybertrain
  module Rails
    # The cybertrain application inside the test process, beside Rails, in
    # place of the compiled test server (config.spec_mode = :inprocess in
    # config/environments/test.rb): specs call its classes, and a request to
    # a cybertrain route is a method call.
    #
    # The framework's loader (Cybertrain::Preview::Embedded) runs the
    # application's source under this Ruby, with what Rails defines too
    # (ApplicationController, I18n, Integer#days) kept apart. This module is
    # what the loader needs from Rails: where the framework is (load_path),
    # which of Rails' files are leftovers of what moved (Leftovers), the
    # environment and the test database. The railtie calls ignore_leftovers!
    # and load! while Rails boots; the application itself boots, on the test
    # database, with the first request or test that needs it (boot!).
    #
    # Not the compiled program: that the application compiles, and streams
    # and WebSockets, are for a run with CYBERTRAIN_SPEC=server.
    module InProcess
      # The specs cannot run in process as they are set up, or need the
      # server. Raised into the test: config.on_unreachable never answers
      # for it, and Rails only with show_exceptions = :all, where it is on
      # stderr too (report).
      class Error < Cybertrain::Rails::Error; end

      LOADER = "cybertrain/preview/embedded".freeze
      # The variables that name a database: the application's alone, never
      # Rails'.
      DATABASE_VARIABLES = %w[CYBERTRAIN_DATABASE CYBERTRAIN_TEST_DATABASE DATABASE_URL].freeze

      # Loading and booting, once each, whichever thread asks first
      # (Capybara's server has its own).
      LOCK = Monitor.new
      # One request at a time while the clock is moved: the application's
      # clock is the process's.
      CLOCK_LOCK = Monitor.new
      private_constant :LOCK, :CLOCK_LOCK

      @loaded = false
      @app = nil
      @booting = false
      @failed = nil
      @leftovers = nil
      @worker = nil
      @packages = nil
      @unreachable = false

      # Prepended to Cybertrain::DB's singleton class (boot_on_demand!).
      module OnDemand
        def with(...) = InProcess.connected { super }
        def with_reading(...) = InProcess.connected { super }
        def transaction(...) = InProcess.connected { super }
      end

      class << self
        # The number of this process among Rails' parallel test workers.
        attr_writer :worker

        # In Rails' test environment, with the mode set and the cybertrain
        # routes on.
        def enabled?
          config = Rails.config
          config.test? && config.routes_enabled? && config.spec_mode == :inprocess
        end

        # Keeps Zeitwerk from the Rails files of classes the cybertrain
        # application defines, and lists them on stderr. Before the main
        # autoloader is set up: a file ignored later comes back with a
        # reload. Returns their paths.
        def ignore_leftovers!(autoloaders)
          remember_failure do
            require_loader
            @leftovers = Leftovers.new(Rails.config, renamed)
            files = @leftovers.ignore!(autoloaders)
            root = "#{Rails.config.rails_root}/"
            files.each do |file|
              warn "[cybertrain] not loaded, the cybertrain application has its class: #{file.delete_prefix(root)}"
            end
            unless files.empty?
              warn "[cybertrain] if Rails still uses one of these (a controller of which only some actions moved), " \
                   "name its class in config.cybertrain.spec_keep_rails: a spec that describes it then tests Rails', and " \
                   "request specs test what moved"
            end
            files
          end
        end

        # Loads the framework and the application, once: gen/ is written
        # again first when it is stale. No database is opened.
        def load!
          LOCK.synchronize do
            return if @loaded

            remember_failure do
              require_loader
              config = Rails.config
              @leftovers&.check_unloaded!
              refresh_generated_files(config)
              load_application(config)
              @leftovers&.attach_directories!
              Isolation.load_helpers
              Cybertrain::Clock.singleton_class.prepend(FollowedClock)
              ::ActionDispatch::Request.prepend(RailsRoutes)
              @loaded = true
            end
          end
          nil
        end

        # Boots the application, once, on Rails' test database when
        # config.database shares it, else on cybertrain's own, made afresh.
        # Returns it.
        def boot!
          return @app if @app

          load!
          share_file
          # The gate first, as a request has it: the thread that has it may
          # want the lock.
          Gate.enter(:cybertrain, "the start of the cybertrain application") { boot_once }
        end

        # From here on a query of the application's boots it too: an example
        # that never said it uses the application (rspec.rb cleans up after
        # it).
        def boot_on_demand!
          Cybertrain::DB.singleton_class.prepend(OnDemand)
        end

        # Runs a request: [status, {lowercase name => [values]}, [body]], as
        # the server would have sent it over HTTP. What the application
        # raises is raised; with a block, it is given to the block, and the
        # answer is the server's 500 when the block returns. A client's
        # fault (a missing parameter) is the server's 400, or with
        # raise_client_faults raised as the rest.
        def call(method, path, headers, body, remote_addr, raise_client_faults: false)
          raise BadGateway, "cybertrain is out of reach (server_unreachable)" if @unreachable

          Isolation.commit_rails_test
          app = boot!
          Isolation.check_thread!("#{method} #{path}")
          request = Cybertrain::Request.new(method, path, headers, body, remote_addr)
          Gate.enter(:cybertrain, "#{method} #{path}") do
            Exchange.new(app, request, raise_client_faults: raise_client_faults).run { |error| block_given? ? yield(error) : raise(error) }
          end
        end

        # Before a test that goes through cybertrain: boots the application,
        # and opens the transaction of TestHelper.cleanup = :transaction.
        def before_test
          boot!
          Isolation.before_test
        end

        # After a test that went through cybertrain (TestHelper.after_test,
        # which has cleaned Rails' database, the shared one included):
        # cybertrain's own database, with the same settings, and the rest
        # of its state (Isolation).
        def after_test
          Isolation.after_test unless @app.nil?
        end

        # Deletes every row of the application's own database, but for
        # TestHelper.keep_tables, and the framework's rows (jobs, cache). For
        # specs that clean up themselves (TestHelper.cleanup = nil):
        # DatabaseCleaner cleans Active Record's database only. Of one shared
        # with Rails it leaves the application's tables to that.
        def clean_database!
          Isolation.clean_database! unless @app.nil?
        end

        # Whether a frame of the stack (Thread::Backtrace::Location) is in the
        # application's code or the framework's: what the compiled program
        # will run too, unlike a spec's.
        def moved_code?(frame)
          file = (frame&.absolute_path || frame&.path).to_s
          loader.application_file?(file) || framework_file?(file)
        end

        # Whether a file is the framework's, or one of its packages'.
        def framework_file?(file)
          file = file.to_s
          framework_code.any? { |dir| file.start_with?(dir) }
        end

        # Runs the block with the application booted, but for what booting
        # itself asks.
        def connected
          if @app.nil? && !@booting
            # Booting may make tables.
            Isolation.leave_rails_transaction
            boot!
          end
          yield
        end

        # Whether the application's classes are there.
        def loaded? = @loaded

        # Whether it is booted, on the test database.
        def booted? = !@app.nil?

        # Runs the block with every request failing as if no server
        # listened (TestHelper.server_unreachable).
        def unreachable
          before = @unreachable
          @unreachable = true
          yield
        ensure
          @unreachable = before
        end

        # The directories of the framework and its packages.
        def load_path
          config = Rails.config
          given = config.spec_load_path || ENV.fetch("CYBERTRAIN_LOAD_PATH", nil)
          given = given.split(File::PATH_SEPARATOR) if given.is_a?(String)
          given = Array(given).map(&:to_s).reject(&:empty?)
          given = spin_load_path(config) if given.empty?
          missing = given.find { |dir| !File.directory?(dir) }
          raise Error, "cybertrain's load path: #{missing} is not a directory" if missing

          given.map { |dir| File.expand_path(dir) }
        end

        # Whether Rails renders what a request raises, an error page in
        # place of the exception (config.action_dispatch.show_exceptions =
        # :all).
        def rendered?(env)
          !["", "rescuable", "none", "false"].include?(env["action_dispatch.show_exceptions"].to_s)
        end

        # Writes an error of the set-up to stderr when the test will only see
        # Rails' page for it.
        def report(error, env)
          warn "[cybertrain] #{error.message}" if rendered?(env)
        end

        # What an error says of a Rails route to a class of cybertrain's.
        def moved_controller(request, name)
          only_rails = defined?(Cybertrain::Rails::RSpec) && Cybertrain::Rails::RSpec.only_rails(name)
          return only_rails if only_rails

          file = @leftovers&.file_of(name)
          why = file ? "#{file} is not loaded, since" : "Rails has no such class:"
          "#{request.request_method} #{request.path} is a Rails route to #{name}, but #{why} that class is the cybertrain " \
            "application's in this process. If Rails still answers this route, name #{name.split("::").first} in " \
            "config.cybertrain.spec_keep_rails; if not, delete the route"
        end

        # What an error says of a request only the server can answer.
        def needs_server(what)
          "#{what}, which config.cybertrain.spec_mode = :inprocess cannot answer: " \
            "run this spec with CYBERTRAIN_SPEC=server"
        end

        private

        def loader = Cybertrain::Preview::Embedded

        def boot_once
          LOCK.synchronize do
            return @app if @app

            @booting = true
            remember_failure do
              Rails.config.test_clock = true
              app = with_test_database { boot_application(Rails.config.database? ? :shared : :own) }
              Gate.keep_log
              Isolation.start
              @app = app
            ensure
              @booting = false
            end
          end
        end

        # Before the application opens a SQLite file that Rails has open too.
        def share_file
          LOCK.synchronize do
            remember_failure do
              config = Rails.config
              path = config.database_env.merge(config.connected_database_env)["CYBERTRAIN_DATABASE"]
              Gate.install(path) if path && File.file?(path)
            end
          end
        end

        # The framework's directory is its repository, with more in it.
        def framework_code
          @framework_code ||= @packages.map { |dir| File.realpath(dir) }.flat_map do |dir|
            File.file?("#{dir}/cybertrain.rb") ? ["#{dir}/cybertrain.rb", "#{dir}/cybertrain/"] : ["#{dir}/"]
          end
        end

        # The constants that stay Rails', by name.
        def renamed
          loader::ALWAYS_RENAMED.map(&:to_s) | Array(Rails.config.spec_keep_rails).map(&:to_s)
        end

        # A set-up that failed fails every test after it with the same
        # error, without another try.
        def remember_failure
          raise @failed if @failed

          yield
        rescue Rails::Error => e
          raise @failed = e
        rescue StandardError => e
          raise @failed = Error.new("the cybertrain application cannot run in this process: " \
                                    "#{e.message} (#{e.class})#{place(e)}")
        end

        # ", at app/ctrain/app/models/article.rb:3": the line of the
        # application an exception came through; the loader's own errors name
        # their file.
        def place(error)
          return "" if !defined?(Cybertrain::Preview::Embedded) || error.is_a?(loader::Error)

          line = error.backtrace&.find { |frame| loader.application_file?(frame) }
          line ? ", at #{line.delete_prefix("#{Rails.config.rails_root}/")}" : ""
        end

        # The database is emptied after each test, so the loader wants proof
        # that it is a test database.
        def boot_application(database)
          loader.boot(database: database)
        rescue Cybertrain::Test::Bundle::Refused => e
          whose = database == :shared ? "config.cybertrain.database shares Rails' test database" : "cybertrain's test database"
          raise Error, "#{whose}, which is emptied after each test, but it cannot be used: #{e.message}"
        end

        # Runs the block without BUNDLER_SETUP, which `bundle exec` sets and
        # RubyGems loads in every Ruby started from here. The loader takes
        # RUBYOPT away from the Ruby that runs bin/gen.rb, but not this one;
        # the bundle would load this gem's gemspec there, and gen would take
        # Cybertrain::Rails for Rails.
        def beside_bundler
          setup = ENV.delete("BUNDLER_SETUP")
          yield
        ensure
          ENV["BUNDLER_SETUP"] = setup if setup
        end

        def require_loader
          return if @packages

          @packages = load_path
          # The loader puts them there too; its search for the packages, and
          # this require, come before.
          $LOAD_PATH.unshift(*@packages)
          if @packages.none? { |dir| File.file?(File.join(dir, "#{LOADER}.rb")) }
            raise Error, "there is no #{LOADER} in #{@packages.join(", ")}: config.cybertrain.spec_mode = :inprocess " \
                         "needs cybertrain 0.7.0 or later (or run with CYBERTRAIN_SPEC=server)"
          end
          require LOADER
        end

        # The -I directories of `spin flags`, as the CLI's own development
        # server reads them: unquoted, each up to the next flag.
        def spin_load_path(config)
          command = [config.cli, "spin", "flags"]
          output, errors, status = Open3.capture3(Rails.outside_bundle, *command, chdir: config.root_path.to_s)
          raise Error, "`#{command.join(" ")}` failed in #{config.root_path}:\n#{errors}" unless status.success?

          flags = output.strip.split(/\s+(?=-)/).select { |flag| flag.start_with?("-I") }
          flags.map { |flag| flag.delete_prefix("-I").strip } - ["", config.root_path.to_s, config.root_path.realpath.to_s]
        rescue SystemCallError => e
          raise Error, "`#{command.join(" ")}` could not run in #{config.root_path} (#{e.message}): install cybertrain, " \
                       "or name the framework's directory and its packages' in CYBERTRAIN_LOAD_PATH"
        end

        def refresh_generated_files(config)
          root = config.root_path.to_s
          config.one_start_at_a_time { beside_bundler { loader.generate!(root) unless loader.gen_current?(root) } }
        end

        def load_application(config)
          root = config.root_path.to_s
          env = config.server_env.merge("CYBERTRAIN_TEST_CLOCK" => "1")
          adapter = Database.application_kind(root, config.app_name) || :sqlite
          Declarations.record do
            loader.load(root: root, packages: @packages, env: env, rename: Array(config.spec_keep_rails), adapter: adapter)
          end
          export(config)
        rescue LoadError => e
          raise Error, "#{e.message}: the cybertrain application's files are loaded with this bundle. " \
                       "A library Ruby ships as a gem must be in the Gemfile's test group " \
                       "(net/smtp is gem \"net-smtp\")"
        rescue TypeError => e
          # "superclass mismatch for class Session", "Billing is not a class";
          # any other is a fault in the application.
          raise unless e.message.match?(/superclass mismatch|is not a (?:class|module)\b/)

          raise Error, "#{e.message} (#{e.backtrace&.first}): this process has that name already, from Rails or a gem. " \
                       "Name it in config.cybertrain.spec_keep_rails, and cybertrain's gets another name in specs"
        end

        # The application may read config.env's variables, and the key of
        # the forwarded session, while it answers: they stay in this
        # process's environment, but for a database's, and win over what it
        # had, as they do in the server's.
        def export(config)
          kept = config.extra_env
          kept[ForwardedSession::KEY_VARIABLE] = config.forward_session_key if config.forward_session?
          kept.except(*DATABASE_VARIABLES).each { |name, value| ENV[name] = value }
        end

        # The configuration was read when the application was loaded, maybe
        # before this process was forked: names the database it has now.
        def with_test_database
          config = Rails.config
          own = config.database? ? {} : own_database_env(config)
          variables = config.connected_database_env.merge(own)
          settings = Cybertrain.config
          settings.database_url = variables["DATABASE_URL"] if variables.key?("DATABASE_URL")
          settings.database_path = variables["CYBERTRAIN_DATABASE"] if variables.key?("CYBERTRAIN_DATABASE")
          before = ENV.fetch("CYBERTRAIN_TEST_DATABASE", nil)
          ENV["CYBERTRAIN_TEST_DATABASE"] = own["CYBERTRAIN_TEST_DATABASE"] unless own.empty?
          yield
        ensure
          ENV["CYBERTRAIN_TEST_DATABASE"] = before unless own.nil? || own.empty?
        end

        # Each of several test processes (parallel_tests' TEST_ENV_NUMBER,
        # Rails' workers) makes its own database afresh: a SQLite file
        # beside storage/test.sqlite3, unless config.env names one. (A MySQL
        # database is the application's to create and name.)
        def own_database_env(config)
          number = @worker || ENV["TEST_ENV_NUMBER"].to_s
          given = ENV.key?("CYBERTRAIN_TEST_DATABASE") || config.extra_env.keys.intersect?(DATABASE_VARIABLES)
          return {} if number.to_s.empty? || given
          return {} if Database.application_kind(config.root_path, config.app_name) == :mysql

          path = "storage/test-#{number}.sqlite3"
          { "CYBERTRAIN_DATABASE" => path, "CYBERTRAIN_TEST_DATABASE" => path }
        end
      end
    end
  end
end

require "cybertrain/rails/in_process/leftovers"
require "cybertrain/rails/in_process/exchange"
require "cybertrain/rails/in_process/declarations"
require "cybertrain/rails/in_process/clock"
require "cybertrain/rails/in_process/isolation"
require "cybertrain/rails/in_process/gate"
require "cybertrain/rails/in_process/rails_routes"
