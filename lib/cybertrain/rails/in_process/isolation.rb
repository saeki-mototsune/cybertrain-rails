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
        # One that takes no write lock, now or by what follows it.
        NO_LOCK = /\A\s*(?:SELECT|PRAGMA|SHOW|EXPLAIN|DESCRIBE|COMMIT|ROLLBACK|SAVEPOINT|RELEASE|SET|ATTACH|DETACH|
                          USE|KILL)\b/ix
        ACTIVE_RECORD_WRITE = /\A\s*(?:INSERT|UPDATE|DELETE|REPLACE|TRUNCATE)\b/i
        # The helpers of cybertrain/test_help/* and the framework file each
        # belongs to: those the application loads.
        HELPERS = %w[rate_limit jobs mailer mailer/later streams].freeze

        # Every statement of the application goes through this one method of
        # its connection, on SQLite and MySQL, but for scripts and for what
        # opens and ends a transaction on SQLite. `BEGIN IMMEDIATE`, with which
        # a save starts, takes the lock Rails' own transaction has to be
        # committed before.
        module Statements
          def exec_one(sql, *rest)
            Isolation.before_statement(sql)
            super
          end

          def run_statement_now(sql, *rest)
            Isolation.before_statement(sql)
            super
          end

          def exec_script(sql)
            Isolation.before_statement(sql)
            super
          end
        end

        # An Active Record write to the shared database while cybertrain has a
        # transaction on it: the test's (TestHelper.cleanup = :transaction), or
        # on SQLite any (leave_rails_transaction says why).
        class ActiveRecordWrites
          def start(_name, _id, payload)
            sql = payload[:sql].to_s
            return unless Rails.config.database? && sql.match?(ACTIVE_RECORD_WRITE)

            if !Isolation.in_transaction? && Isolation.sqlite? && Cybertrain::DB.in_transaction_here?
              raise Error, "Active Record writes (#{sql[0, 80]}) inside a transaction of the cybertrain application's: on " \
                           "SQLite the two connections cannot write at once"
            end
            return unless Isolation.in_transaction?

            raise Error, "Active Record writes (#{sql[0, 80]}) while this test runs in a transaction of the cybertrain " \
                         "application's connection (Cybertrain::Rails::TestHelper.cleanup = :transaction), which it " \
                         "cannot join: use cleanup = :deletion, or create the rows with the cybertrain models"
          end

          def finish(_name, _id, _payload) = nil
        end

        @wrote = false
        @thread = nil
        @commits = false
        @committed = false

        class << self
          # Whether every test's rows are deleted after it, a test that never
          # said it uses cybertrain included (rspec.rb).
          attr_writer :commits

          # Told of every statement of the application's that may leave a row
          # (rspec/context_rows.rb).
          attr_writer :observer

          # Once the application is loaded: its test helpers, for the
          # subsystems it has. The top-level methods they and the framework's
          # harness define (assert_equal, travel_to, setup) are for its own
          # test programs, whose runner reads what they note: a spec has its
          # own, or none.
          def load_helpers
            HELPERS.each do |name|
              loaded = $LOADED_FEATURES.any? { |file| file.end_with?("/cybertrain/#{name}.rb") }
              require "cybertrain/test_help/#{name}" if loaded
            end
            Object.private_instance_methods(false).each do |name|
              file = Object.instance_method(name).source_location&.first
              Object.send(:remove_method, name) if file && test_file?(file)
            end
          end

          # Once it is booted.
          def start
            Cybertrain::DB::Connection.prepend(Statements)
            ::ActiveSupport::Notifications.subscribe("sql.active_record", ActiveRecordWrites.new)
            Cybertrain::CurrentAttributes.reset_all if Cybertrain.const_defined?(:CurrentAttributes)
            begin_case
          end

          def before_statement(sql)
            leave_rails_transaction unless sql.match?(NO_LOCK)
            return if sql.match?(NO_ROWS)

            @wrote = true
            @observer&.wrote(:cybertrain, sql)
          end

          def sqlite? = Database.kind_of(::ActiveRecord::Base.connection_db_config.adapter) == :sqlite

          # Whether the application's code has written since the last cleanup.
          def wrote? = @wrote

          # Or a transaction of Rails' was committed for it.
          def dirty? = @wrote || @committed

          # Before cybertrain answers a request on the database it shares with
          # Rails, or writes to it: the transaction rspec-rails opened for an
          # untagged example is committed, so that both see each other's rows,
          # and the example's are deleted after it. With a block, an open
          # transaction that is not that one is given to it. Active Record's
          # query cache is off from then on (Rails.read_afresh).
          def commit_rails_test
            return if in_transaction? || !Rails.config.database?

            Rails.read_afresh
            ::ActiveRecord::Base.connection_pool.with_connection do |connection|
              next unless connection.transaction_open?

              if connection.open_transactions == 1 && !connection.current_transaction.joinable? && @commits && TestHelper.cleanup
                @committed = true
                connection.commit_transaction
              elsif block_given?
                yield
              end
            end
          end

          # Before cybertrain writes. Any other open transaction of Active
          # Record's is an error on SQLite: both would write to one file, and
          # neither library would know (Gate).
          def leave_rails_transaction
            commit_rails_test do
              next unless sqlite?

              raise Error, "the cybertrain application writes while Active Record has a transaction open on the same " \
                           "SQLite database, where the two connections cannot write at once: end the transaction " \
                           "first, or, when it is the test's own, tag the example `cybertrain: true` (Minitest: " \
                           "include Cybertrain::Rails::TestHelper)"
            end
          end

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

          # Every row, whoever wrote it (InProcess.clean_database!).
          def clean_database!
            Cybertrain::Preview::Embedded.clean_database!(keep: TestHelper.keep_tables) unless Rails.config.database?
            Cybertrain::DB.with do |connection|
              tables = Cybertrain::Test::Database::FRAMEWORK_TABLES & Cybertrain::DB::Dialect.table_names(connection)
              (tables - TestHelper.keep_tables).each do |table|
                Cybertrain::DB::Dialect.test_database_clear_table(connection, table)
              end
            end
            @wrote = false
            @committed = false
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
            clean_database! if dirty? && TestHelper.cleanup
          end

          def test_file?(file)
            file = File.realpath(file)
            InProcess.framework_file?(file) && file.match?(%r{/cybertrain/test(?:\.rb\z|/)})
          rescue SystemCallError
            # An eval's.
            false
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
