require "socket"
require "active_support/concern"
require "cybertrain/rails"
require "cybertrain/rails/redirects"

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
    #
    # Whether a cybertrain route answers with the headers the Rails
    # controller it replaced did (the controller's route drawn after the
    # cybertrain one) is checked by assert_headers_match_rails, which sends
    # the request to each:
    #
    #   assert_headers_match_rails { get "/api/v1/rates" }
    module TestHelper
      extend ActiveSupport::Concern
      include Redirects

      included do
        if Cybertrain::Rails.config.routes_enabled?
          self.use_transactional_tests = false if respond_to?(:use_transactional_tests=)
          setup { Cybertrain::Rails::TestHelper.before_test } if respond_to?(:setup)
          teardown { Cybertrain::Rails::TestHelper.after_test } if respond_to?(:teardown)
        end
      end

      # A first build of the compiled loop can take minutes.
      BOOT_TIMEOUT = 600

      # Tables clean_database! never empties: Rails' own, and cybertrain's
      # (its jobs, cache... which the running server uses).
      KEPT_TABLES = %w[schema_migrations ar_internal_metadata].freeze
      KEPT_PATTERN = /\Acybertrain_/

      CLEANUPS = [:deletion, :transaction, nil].freeze

      # Headers header_mismatches leaves out: they differ from one response
      # to the next, or between two servers, whoever answers.
      UNCOMPARED_HEADERS = %w[date server content-length x-request-id x-runtime set-cookie].freeze

      # Fails, listing each difference, unless the request the block makes
      # gets the same status and headers (but UNCOMPARED_HEADERS and
      # ignore:) from the Rails route drawn after the cybertrain one as
      # from cybertrain. See TestHelper.header_mismatches. The test's
      # response is cybertrain's afterwards.
      def assert_headers_match_rails(ignore: [], &block)
        raise ArgumentError, "assert_headers_match_rails takes a block that makes the request" unless block

        mismatches = TestHelper.header_mismatches(ignore: ignore) do
          block.call
          response
        end
        message = "the cybertrain route's response differs from Rails':\n  #{mismatches.join("\n  ")}"
        assert mismatches.empty?, message
      end

      @mutex = Mutex.new
      @started = false
      @failed = nil
      @cleanup = :deletion
      @keep_tables = []

      # In the cybertrain application's tmp/: held while a test process
      # migrates and starts its server. Each `cybertrain server` builds the
      # application when its binary is stale, and nothing else keeps the
      # workers' builds apart: together, every worker compiled the same
      # build/bin/NAME at once. The first to hold the lock builds; the
      # others then find the binary current and only start it.
      START_LOCK = Configuration::START_LOCK

      # Rails' parallel workers are forked: each boots its own application
      # (config.spec_mode :inprocess).
      if defined?(::ActiveSupport::Testing::Parallelization)
        ::ActiveSupport::Testing::Parallelization.after_fork_hook { |number| InProcess.worker = number }
      end

      class << self
        # What runs after each test that used the server: :deletion (the
        # default) runs clean_database!, nil nothing (for an application
        # that cleans up its own way, with DatabaseCleaner for instance).
        #
        # :transaction, with config.spec_mode :inprocess, runs each test in a
        # transaction of the cybertrain application's connection and rolls
        # it back: faster, for tests that write with the cybertrain models
        # and make their requests in their own thread. On a database shared
        # with Rails an Active Record write is an error there, and so is a
        # real browser's request, which comes from another thread. With the
        # compiled server it cleans as :deletion does: the server has its own
        # connection.
        attr_reader :cleanup

        def cleanup=(value)
          value = value.to_sym unless value.nil?
          unless CLEANUPS.include?(value)
            raise ArgumentError, "cleanup must be :deletion, :transaction or nil, not #{value.inspect}"
          end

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

        # Whether clean_database! leaves a table as it is.
        def kept_table?(name)
          KEPT_TABLES.include?(name) || name.match?(KEPT_PATTERN) || keep_tables.include?(name)
        end

        # The teardown of a test that included the module (and the RSpec
        # tag's after hook).
        def after_test
          return unless Cybertrain::Rails.config.routes_enabled?

          begin
            clean_database! if cleanup == :deletion || (cleanup == :transaction && !undone?)
          ensure
            InProcess.after_test if InProcess.enabled?
          end
        end

        # The setup of a test that included the module (and the RSpec tag's
        # before hook).
        def before_test
          start_server
          read_afresh
          InProcess.before_test if InProcess.enabled?
        end

        # Turns Active Record's query cache off for the rest of the running
        # test. Rails (executor_around_test_case) and rspec-rails from 8.1.1
        # run a test in the executor, which turns it on, and a write of
        # cybertrain's, on a connection of its own, does not clear it: the
        # same count before and after a request would answer the same number.
        def read_afresh
          return unless Cybertrain::Rails.config.routes_enabled? && defined?(::ActiveRecord::Base)

          ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).each(&:disable_query_cache!)
        end

        # Starts the server for this test process, once. CTRAIN_TEST_PORT
        # names the port to use; otherwise a free one is picked. Nothing
        # happens while the routes are switched off (CYBERTRAIN_ROUTES=off).
        #
        # The server gets CYBERTRAIN_TEST_CLOCK=1, and config.test_clock is
        # turned on: while a test moves Time.now (travel_to, freeze_time),
        # each request carries it in X-Cybertrain-Test-Time and the server
        # handles the request at that time (to the second).
        #
        # With config.spec_mode :inprocess there is no server: the
        # application is booted in this process.
        def start_server
          @mutex.synchronize do
            return if @started
            return InProcess.boot! if InProcess.enabled?
            # A server that did not start (a build that failed, mostly) is
            # not started again for every test after it: each try would
            # compile the application again to fail the same way.
            raise @failed if @failed

            config = Cybertrain::Rails.config
            return unless config.routes_enabled?

            config.port = Integer(ENV.fetch("CTRAIN_TEST_PORT") { free_port(config.host) })
            config.spawn = true
            config.boot_timeout = [config.boot_timeout.to_i, BOOT_TIMEOUT].max
            begin
              config.one_start_at_a_time do
                if config.database?
                  follow_parallel_worker(config)
                else
                  migrate(config)
                end
                config.env = { "CYBERTRAIN_TEST_CLOCK" => "1" }.merge(config.env.to_h { |k, v| [k.to_s, v] })
                config.test_clock = true
                Cybertrain::Rails.supervisor.ensure_running(exit_is_failure: true)
              end
            rescue Error => e
              @failed = e
              raise
            end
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
              InProcess.unreachable { yield }
            ensure
              config.port = port
              config.spawn = spawn
              closed.close
            end
          end
        end

        # Runs the block twice, first with the cybertrain routes switched off
        # (so the Rails route drawn after the cybertrain one answers), then
        # on, and returns how the two responses differ: their status and
        # each header but UNCOMPARED_HEADERS and ignore: (names compared
        # without case), as an Array of lines, empty when they match. The
        # block makes the request and returns the response (an object with
        # status and headers, such as an integration test's response, or a
        # Rack response Array). For requests that change nothing: the
        # request is made twice. The setting is the process's, as
        # server_unreachable's is.
        #
        #   expect(Cybertrain::Rails::TestHelper.header_mismatches { get "/x"; response }).to be_empty
        def header_mismatches(ignore: [])
          raise ArgumentError, "header_mismatches takes a block that makes the request" unless block_given?

          config = Cybertrain::Rails.config
          enabled = config.routes_enabled
          begin
            config.routes_enabled = false
            rails = response_snapshot(yield)
          ensure
            config.routes_enabled = enabled
          end
          cybertrain = response_snapshot(yield)
          compare_responses(rails, cybertrain, UNCOMPARED_HEADERS + Array(ignore).map { |n| n.to_s.downcase })
        end

        # Forget that the server was started, and the cleanup settings (the
        # gem's own tests).
        def reset!
          @mutex.synchronize do
            @started = false
            @failed = nil
            @cleanup = :deletion
            @keep_tables = []
          end
        end

        private

        # With cleanup :transaction, whether Rails' database is as it was, or
        # will be: the cybertrain application's transaction holds the shared
        # one (InProcess.after_test ends it), or Rails has a transaction of
        # its own on it.
        def undone?
          return false unless InProcess.enabled?
          return true if Cybertrain::Rails.config.database? || !defined?(::ActiveRecord::Base)

          ::ActiveRecord::Base.connection_pool.with_connection(&:transaction_open?)
        end

        def response_snapshot(response)
          status, headers = response.is_a?(Array) ? response.first(2) : [response.status, response.headers]
          normalized = {}
          headers.each do |name, value|
            normalized[name.to_s.downcase] = Array(value).join("\n")
          end
          [status.to_i, normalized]
        end

        def compare_responses(rails, cybertrain, ignored)
          mismatches = []
          mismatches << "status: Rails #{rails[0]}, cybertrain #{cybertrain[0]}" if rails[0] != cybertrain[0]
          names = (rails[1].keys | cybertrain[1].keys).sort - ignored
          names.each do |name|
            expected = rails[1][name]
            actual = cybertrain[1][name]
            next if expected == actual

            mismatches << "#{name}: Rails #{expected ? expected.inspect : "none"}, " \
                          "cybertrain #{actual ? actual.inspect : "none"}"
          end
          mismatches
        end

        # Points cybertrain at the database this process uses, which is not
        # database.yml's in one of Rails' parallel workers.
        def follow_parallel_worker(config)
          variables = config.connected_database_env
          config.env = variables.merge(config.env.to_h { |k, v| [k.to_s, v] }) unless variables.empty?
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
