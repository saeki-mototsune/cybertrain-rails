module Cybertrain
  module Rails
    module InProcess
      # What one test must not leave to the next in the application's side of
      # the process: the rows it wrote (its database, or the one shared with
      # Rails, whose ordinary tables TestHelper.clean_database! empties), the
      # framework's own tables (queued jobs, cache, messages), and what the
      # framework's tests start without: mail, rate limits, the current
      # attributes, locale, time zone, log tags and a moved clock
      # (Cybertrain::Test's reset hooks, run here as `cybertrain test` runs
      # them).
      module Isolation
        # A statement that cannot leave a row: whatever else is run counts as
        # a write.
        NO_ROWS = /\A\s*(?:SELECT|PRAGMA|SHOW|EXPLAIN|DESCRIBE|BEGIN|START|COMMIT|ROLLBACK|SAVEPOINT|RELEASE|SET|
                          ATTACH|DETACH|ANALYZE|CREATE|ALTER|DROP|USE|KILL)\b/ix
        ACTIVE_RECORD_WRITE = /\A\s*(?:INSERT|UPDATE|DELETE|REPLACE|TRUNCATE)\b/i
        # The helpers of cybertrain/test_help/* and the framework file each
        # belongs to: those the application loads.
        HELPERS = %w[rate_limit jobs mailer mailer/later streams].freeze

        # Every statement of the application goes through this one method of
        # its connection, on SQLite and MySQL, but for scripts.
        module Statements
          def run_statement_now(sql, *rest)
            Isolation.wrote! unless sql.match?(NO_ROWS)
            super
          end

          def exec_script(sql)
            Isolation.wrote! unless sql.match?(NO_ROWS)
            super
          end
        end

        # An Active Record write inside a test that holds the shared database
        # in cybertrain's transaction (TestHelper.cleanup = :transaction).
        class ActiveRecordWrites
          def start(_name, _id, payload)
            sql = payload[:sql].to_s
            return unless Isolation.in_transaction? && Rails.config.database? && sql.match?(ACTIVE_RECORD_WRITE)

            raise Error, "Active Record writes (#{sql[0, 80]}) while this test runs in a transaction of the cybertrain " \
                         "application's connection (Cybertrain::Rails::TestHelper.cleanup = :transaction), which it " \
                         "cannot join: use cleanup = :deletion, or create the rows with the cybertrain models"
          end

          def finish(_name, _id, _payload) = nil
        end

        @wrote = false
        @thread = nil

        class << self
          # Once the application is loaded: its test helpers, for the
          # subsystems it has. The top-level methods they and the framework's
          # harness define (assert_equal, travel_to, setup) are for its own
          # test programs: a spec has its own, or none.
          def load_helpers
            HELPERS.each do |name|
              loaded = $LOADED_FEATURES.any? { |file| file.end_with?("/cybertrain/#{name}.rb") }
              require "cybertrain/test_help/#{name}" if loaded
            end
            Object.private_instance_methods(false).each do |name|
              file = Object.instance_method(name).source_location&.first
              Object.send(:remove_method, name) if file && file.include?("/cybertrain/test/")
            end
          end

          # Once it is booted.
          def start
            Cybertrain::DB::Connection.prepend(Statements)
            ::ActiveSupport::Notifications.subscribe("sql.active_record", ActiveRecordWrites.new)
            Cybertrain::CurrentAttributes.reset_all if Cybertrain.const_defined?(:CurrentAttributes)
            begin_case
          end

          def wrote! = @wrote = true

          # Whether the application's code has written since the last cleanup.
          def wrote? = @wrote

          def in_transaction? = !@thread.nil?

          # With cleanup :transaction: everything the application writes from
          # here on, in this thread, is undone by after_test.
          def before_test
            return if TestHelper.cleanup != :transaction || in_transaction?

            Cybertrain::DB.begin_test_transaction
            @thread = Thread.current
          end

          # Another thread (Capybara's server, for a real browser) has a
          # connection of its own.
          def check_thread!(request)
            return if @thread.nil? || @thread == Thread.current

            raise Error, "#{request} comes from another thread (a browser's request, through Capybara's server), which " \
                         "does not see the rows of this test: Cybertrain::Rails::TestHelper.cleanup = :transaction " \
                         "is for specs that call the application in their own thread. Use cleanup = :deletion"
          end

          # Puts everything back, each part whether or not another failed.
          def after_test
            roll_back
          ensure
            begin
              clean_rows
            ensure
              reset
            end
          end

          # The state in memory.
          def reset
            Cybertrain::Test.case_cleanup
            Cybertrain::CurrentAttributes.reset_all if Cybertrain.const_defined?(:CurrentAttributes)
            begin_case
          end

          private

          def roll_back
            return unless in_transaction?

            @thread = nil
            Cybertrain::DB.rollback_test_transaction
            @wrote = false
          end

          def clean_rows
            return unless @wrote && TestHelper.cleanup

            Cybertrain::Preview::Embedded.clean_database!(keep: TestHelper.keep_tables) unless Rails.config.database?
            Cybertrain::DB.with do |connection|
              tables = Cybertrain::Test::Database::FRAMEWORK_TABLES & Cybertrain::DB::Dialect.table_names(connection)
              (tables - TestHelper.keep_tables).each do |table|
                Cybertrain::DB::Dialect.test_database_clear_table(connection, table)
              end
            end
            @wrote = false
          end

          # The harness records what a hook raises in place of raising it.
          # The hooks may write (a rate limiter that counts in the cache).
          def begin_case
            Cybertrain::Test.case_begin
            @wrote = false
            return if Cybertrain::Test.last_status.empty?

            raise Error, "cybertrain's state could not be reset between tests: #{Cybertrain::Test.last_message}"
          end
        end
      end
    end
  end
end
