require "socket"
require "active_support/concern"
require "cybertrain/rails"

module Cybertrain
  module Rails
    # Integration and system tests that go through cybertrain routes.
    #
    #   # test/test_helper.rb
    #   require "cybertrain/rails/test_help"
    #
    #   # test/integration/articles_test.rb
    #   class ArticlesTest < ActionDispatch::IntegrationTest
    #     include Cybertrain::Rails::TestHelper
    #
    #     test "lists articles" do
    #       get articles_path
    #       assert_response :success
    #     end
    #   end
    #
    # The first test that includes it starts the cybertrain application
    # once for the test process, the way the development server is started
    # (`cybertrain server`, with CYBERTRAIN_ENV=test, so the compiled loop
    # and cybertrain's test settings), on a free port of its own so a
    # development server on 3100 is never the one answering. With a shared
    # database it gets Rails' test database; without one, `cybertrain db
    # migrate` brings cybertrain's own test database up to date first. The
    # server is stopped when the test process exits.
    #
    # The cybertrain server is another process with its own connection: it
    # sees only committed rows. Including the module turns off
    # transactional tests for that class (use_transactional_tests = false),
    # so fixtures and the rows a test creates are committed and visible
    # to it, and after each test deletes every row the test left
    # (clean_database!; TestHelper.cleanup = nil leaves that to you).
    #
    # With the cybertrain routes switched off (CYBERTRAIN_ROUTES=off, to run
    # the same tests against the Rails controllers the routes drawn after
    # them lead to), including the module changes nothing: no server, the
    # transactions stay on, no cleanup.
    #
    # What the application does while the server is down (the 502, or
    # config.cybertrain.on_unreachable's answer) is tested inside
    # server_unreachable's block, which needs no server and no include:
    #
    #   Cybertrain::Rails::TestHelper.server_unreachable do
    #     get articles_path
    #     assert_response :bad_gateway
    #   end
    module TestHelper
      extend ActiveSupport::Concern

      included do
        if Cybertrain::Rails.config.routes_enabled?
          self.use_transactional_tests = false if respond_to?(:use_transactional_tests=)
          setup { Cybertrain::Rails::TestHelper.start_server } if respond_to?(:setup)
          teardown { Cybertrain::Rails::TestHelper.after_test } if respond_to?(:teardown)
        end
      end

      # A first build of the compiled loop can take minutes.
      BOOT_TIMEOUT = 600

      # Tables clean_database! never empties: Rails' own, and cybertrain's
      # (its jobs, cache... which the running server uses).
      KEPT_TABLES = %w[schema_migrations ar_internal_metadata].freeze
      KEPT_PATTERN = /\Acybertrain_/

      CLEANUPS = [:deletion, nil].freeze

      @mutex = Mutex.new
      @started = false
      @cleanup = :deletion
      @keep_tables = []

      class << self
        # What runs after each test that used the server: :deletion (the
        # default) runs clean_database!, nil nothing (for an application
        # that cleans up its own way, with DatabaseCleaner for instance).
        attr_reader :cleanup

        def cleanup=(value)
          value = value.to_sym unless value.nil?
          raise ArgumentError, "cleanup must be :deletion or nil, not #{value.inspect}" unless CLEANUPS.include?(value)

          @cleanup = value
        end

        # More tables clean_database! leaves as they are (names, as Strings
        # or Symbols), besides schema_migrations, ar_internal_metadata and
        # cybertrain_*: tables of reference data a migration fills, say.
        attr_reader :keep_tables

        def keep_tables=(names)
          @keep_tables = Array(names).map(&:to_s)
        end

        # Deletes every row of every table of ActiveRecord::Base's database
        # but the kept ones, with foreign keys unchecked meanwhile. Rows
        # are deleted, not truncated: the tables, their sequences and the
        # schema stay. Fixtures are loaded again before the next test.
        def clean_database!
          return unless defined?(::ActiveRecord::Base)

          ::ActiveRecord::Base.connection_pool.with_connection do |connection|
            tables = connection.tables.reject { |name| kept_table?(name) }
            connection.disable_referential_integrity do
              tables.each { |name| connection.delete("DELETE FROM #{connection.quote_table_name(name)}") }
            end
          end
          # The fixtures' rows are gone: the next test must insert them again.
          ::ActiveRecord::FixtureSet.reset_cache if defined?(::ActiveRecord::FixtureSet)
        end

        # The teardown of a test that included the module (and the RSpec
        # tag's after hook).
        def after_test
          return unless Cybertrain::Rails.config.routes_enabled?

          clean_database! if cleanup == :deletion
        end

        # Starts the server for this test process, once. CTRAIN_TEST_PORT
        # names the port to use; otherwise a free one is picked. Nothing
        # happens while the routes are switched off (CYBERTRAIN_ROUTES=off).
        #
        # The server gets CYBERTRAIN_TEST_CLOCK=1, and config.test_clock is
        # turned on: while a test moves Time.now (travel_to, freeze_time),
        # each request carries it in X-Cybertrain-Test-Time and the server
        # handles the request at that time (to the second).
        def start_server
          @mutex.synchronize do
            return if @started

            config = Cybertrain::Rails.config
            return unless config.routes_enabled?

            config.port = Integer(ENV.fetch("CTRAIN_TEST_PORT") { free_port(config.host) })
            config.spawn = true
            config.boot_timeout = [config.boot_timeout.to_i, BOOT_TIMEOUT].max
            if config.database?
              follow_parallel_worker(config)
            else
              migrate(config)
            end
            config.env = { "CYBERTRAIN_TEST_CLOCK" => "1" }.merge(config.env.to_h { |k, v| [k.to_s, v] })
            config.test_clock = true
            Cybertrain::Rails.supervisor.ensure_running
            @started = true
          end
        end

        # Runs the block with the cybertrain server out of reach: requests
        # to cybertrain routes find nothing listening and fail at once with
        # BadGateway (config.cybertrain.on_unreachable is asked, when set),
        # whether or not start_server has started a server in this process.
        # That server keeps running, and answers again after the block.
        #
        # For the block the configuration points at a port this process
        # holds without listening on it, and starting a server is off (so
        # nothing waits boot_timeout for one). The configuration is the
        # process's: with tests run in parallel threads, the other threads'
        # requests fail too. Rails' default, parallel processes, is fine.
        def server_unreachable
          raise ArgumentError, "server_unreachable takes a block" unless block_given?

          @mutex.synchronize do
            config = Cybertrain::Rails.config
            port = config.port
            spawn = config.spawn
            # Bound, never listening: a connection is refused, and no
            # other process can be given the port meanwhile.
            closed = Socket.new(Addrinfo.ip(config.host).afamily, :STREAM)
            begin
              closed.bind(Addrinfo.tcp(config.host, 0))
              config.port = closed.local_address.ip_port
              config.spawn = false
              yield
            ensure
              config.port = port
              config.spawn = spawn
              closed.close
            end
          end
        end

        # Forget that the server was started, and the cleanup settings (the
        # gem's own tests).
        def reset!
          @mutex.synchronize do
            @started = false
            @cleanup = :deletion
            @keep_tables = []
          end
        end

        private

        def kept_table?(name)
          KEPT_TABLES.include?(name) || name.match?(KEPT_PATTERN) || keep_tables.include?(name)
        end

        # Rails' parallel test workers each connect to a database of their
        # own (storage/test.sqlite3-0, -1...): point cybertrain at the one
        # this process uses, not at database.yml's.
        def follow_parallel_worker(config)
          return unless defined?(::ActiveRecord::Base) && ::ActiveRecord::Base.connected?

          db_config = ::ActiveRecord::Base.connection_db_config
          return unless db_config.name.to_s == config.database_name

          variables = Database.env_for(db_config.configuration_hash, root: config.rails_root)
          config.env = variables.merge(config.env.to_h { |k, v| [k.to_s, v] })
        end

        def migrate(config)
          command = [config.cli, "db", "migrate"]
          return if system(Rails.outside_bundle(config.cli_env), *command, chdir: config.root_path.to_s)

          raise Error, "`#{command.join(" ")}` failed in #{config.root_path} (CYBERTRAIN_ENV=test)"
        end

        def free_port(host)
          server = TCPServer.new(host, 0)
          server.addr[1]
        ensure
          server&.close
        end
      end
    end
  end
end
