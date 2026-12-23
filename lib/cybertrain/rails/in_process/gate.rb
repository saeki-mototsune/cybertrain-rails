require "tmpdir"

module Cybertrain
  module Rails
    module InProcess
      # Keeps Active Record and the cybertrain application from using the
      # SQLite file they share at the same time, from two threads (a
      # browser's request, through Capybara's server, while the example goes
      # on).
      #
      # The process has two copies of the SQLite library: the sqlite3 gem's,
      # built into it, and the system's, which the framework links. A lock on
      # a file excludes other processes, and SQLite keeps account of its own
      # connections in memory; neither tells one copy what the other does.
      # Both would write at once, and the file would lose rows or be corrupt.
      #
      # So the two sides take turns. A side is in while one of its threads
      # is: Active Record for each statement and from BEGIN to the end of the
      # transaction, cybertrain for a request, and outside one for what it
      # does with a connection. Threads of one side are in together (within
      # one copy SQLite's own locks hold), and a thread that is in on one
      # side may enter on the other: it does one thing at a time.
      #
      # Installed when the application boots, only where it is needed.
      module Gate
        # How long a thread waits, in seconds: for a transaction that is
        # open, which its thread may keep open until this one is done (the
        # example that waits for the page), and for work under way. The first
        # is less than a browser driver waits for a page.
        OPEN_LIMIT = 4
        WORK_LIMIT = 30
        SIDES = { rails: "Active Record", cybertrain: "the cybertrain application" }.freeze

        # One thread on one side: its key is a connection with a transaction
        # open, nil while it works.
        Hold = Struct.new(:side, :thread, :key, :what, :place)

        # Prepended to Active Record's SQLite adapter. Every statement goes
        # through with_raw_connection; the others open the file, or close it.
        module Adapter
          def with_raw_connection(...) = Gate.active_record(self) { super }
          def verify!(...) = Gate.active_record(self) { super }
          def reconnect!(...) = Gate.active_record(self) { super }
          def reset!(...) = Gate.active_record(self) { super }
          def disconnect!(...) = Gate.active_record(self) { super }
        end

        # Prepended to Cybertrain::DB::Pool: all that the application asks of
        # its connections.
        module Pool
          def with(...) = Gate.enter(:cybertrain) { super }

          # Until checkin_transaction, whatever is in between.
          def checkout_transaction(...)
            Gate.enter(:cybertrain) do
              super.tap { |connection| Gate.open(connection) }
            end
          end

          def checkin_transaction(connection)
            super
          ensure
            Gate.close(connection)
          end

          def close_all(...)
            Gate.enter(:cybertrain) { super }
          ensure
            @connections.each { |connection| Gate.close(connection) }
          end
        end

        @mutex = Mutex.new
        @changed = ConditionVariable.new
        @holds = []
        @waiting = []
        @file = nil
        @kept = nil

        class << self
          def installed? = !@file.nil?

          # Before the application opens the file at path, which it shares
          # with Rails; nothing is done when one library serves both.
          def install(path)
            return if installed? || one_library?

            Cybertrain::DB::Pool.prepend(Pool)
            ::ActiveRecord::ConnectionAdapters::SQLite3Adapter.prepend(Adapter)
            ::ActiveSupport::ForkTracker.after_fork { forget }
            @file = File.realpath(path)
            ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).each do |pool|
              pool.connections.each { |connection| note_transaction(connection) if gated?(connection) }
            end
          end

          # Once the application has opened the file, and maybe given it a
          # write-ahead log. When the last connection of one copy closes, that
          # copy ends the log and deletes its file, which the other goes on
          # writing to: the rows are lost. Active Record may close all of its
          # own (clear_all_connections!), so this one stays. It has to read to
          # count.
          def keep_log
            return unless installed?

            @kept ||= ::SQLite3::Database.new(@file)
            @kept.execute("SELECT COUNT(*) FROM sqlite_master")
          end

          # Runs the block with side in. what is said of it to a thread that
          # waits too long.
          def enter(side, what = nil)
            return yield unless installed?

            hold = Hold.new(side, Thread.current, nil, what)
            wait(hold)
            begin
              yield
            ensure
              leave(hold)
            end
          end

          # Runs the block, a call of an Active Record connection. Whether a
          # transaction is open after it is SQLite's to say, however it began
          # or ended.
          def active_record(connection)
            return yield unless installed? && gated?(connection)

            enter(:rails) do
              yield
            ensure
              note_transaction(connection)
            end
          end

          # From here on this thread is in, by a transaction on one of
          # cybertrain's connections.
          def open(connection)
            place = place_in(caller_locations(1))
            change { @holds << Hold.new(:cybertrain, Thread.current, connection, nil, place) }
          end

          def close(connection)
            change { @holds.reject! { |hold| hold.key.equal?(connection) } }
          end

          private

          def change = @mutex.synchronize { yield.tap { @changed.broadcast } }

          def leave(hold) = change { @holds.reject! { |other| other.equal?(hold) } }

          # In a forked process the other threads are gone, and Rails has
          # connections of its own.
          def forget
            @mutex = Mutex.new
            @changed = ConditionVariable.new
            @holds = []
            @waiting = []
          end

          # First come, first served, or a side that works without a pause
          # would keep the other out. But a side that is in admits its own at
          # once: what is in may be waiting for them.
          def wait(hold)
            since = now
            @mutex.synchronize do
              @waiting << hold
              while (other = blocker(hold))
                left = since + (other.key ? OPEN_LIMIT : WORK_LIMIT) - now
                raise Error, refusal(hold, other) if left <= 0

                @changed.wait(@mutex, left)
              end
              @holds << hold
            ensure
              @waiting.reject! { |waiting| waiting.equal?(hold) }
              @changed.broadcast
            end
          end

          def blocker(hold)
            others = @holds.reject { |other| other.thread == hold.thread }
            blocking = others.select { |other| other.side != hold.side }
            return blocking.find(&:key) || blocking.first unless blocking.empty?
            return if @holds.any? { |other| other.side == hold.side || other.thread == hold.thread }

            @waiting.take_while { |other| !other.equal?(hold) }.find { |other| other.side != hold.side }
          end

          def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          def gated?(adapter)
            file = adapter.instance_variable_get(:@cybertrain_file)
            unless file
              file = File.realpath(adapter.instance_variable_get(:@config)[:database].to_s, ::Rails.root.to_s)
              adapter.instance_variable_set(:@cybertrain_file, file)
            end
            file == @file
          rescue SystemCallError
            # No such file yet: not the one that is shared.
            false
          end

          # All in one step: with one connection for several threads, another
          # may end the transaction meanwhile.
          def note_transaction(adapter)
            change do
              raw = adapter.instance_variable_get(:@raw_connection)
              open = !raw.nil? && !raw.closed? && raw.transaction_active?
              if !open
                @holds.reject! { |hold| hold.key.equal?(adapter) }
              elsif @holds.none? { |hold| hold.key.equal?(adapter) }
                # A test's transaction is the example's, whichever thread sent
                # the statement (Rails gives them all one connection).
                owner = adapter.owner
                thread = owner.is_a?(Thread) ? owner : Thread.current
                @holds << Hold.new(:rails, thread, adapter, nil, place_in(caller_locations(1)))
              end
            end
          end

          # Whether a lock taken by one side's library is seen by the other's:
          # tried on a file of its own, since two copies may be of one version
          # and one copy may be linked in two ways.
          def one_library?
            Dir.mktmpdir do |dir|
              path = File.join(dir, "probe.sqlite3")
              ours = Cybertrain::DB::Connection.new(path)
              theirs = ::SQLite3::Database.new(path)
              ours.exec_script("BEGIN IMMEDIATE")
              begin
                theirs.execute("BEGIN IMMEDIATE")
                false
              rescue ::SQLite3::BusyException
                true
              end
            ensure
              theirs&.close
              ours&.close
            end
          end

          def refusal(hold, other)
            "#{subject(hold)} waited #{other.key ? OPEN_LIMIT : WORK_LIMIT} seconds for the SQLite database it shares " \
              "with #{SIDES[other.side]}, which #{state(other)}. With config.cybertrain.spec_mode = :inprocess the two " \
              "cannot use the file at once: this process has two copies of the SQLite library, and neither sees the " \
              "other's locks. #{cure(other)}"
          end

          def subject(hold) = hold.what || SIDES[hold.side]

          def state(other)
            thread = place_in(other.thread.backtrace_locations)
            thread = "its thread is at #{thread}" if thread
            return ["is still at work#{" (#{other.what})" if other.what}", thread].compact.join("; ") unless other.key

            ["has a transaction open#{", begun at #{other.place}" if other.place}", thread].compact.join("; ")
          end

          def cure(other)
            if other.key.nil?
              "Let one finish before the other starts: wait for what the page shows before the example goes on"
            elsif Isolation.in_transaction?
              "The transaction is the test's own (Cybertrain::Rails::TestHelper.cleanup = :transaction): use " \
                "cleanup = :deletion"
            else
              "End the transaction before the other side is asked for anything; when it is the test's own " \
                "(use_transactional_tests), tag the example `cybertrain: true` (Minitest: include " \
                "Cybertrain::Rails::TestHelper)"
            end
          end

          # The first frame in the Rails application, its specs and app/ctrain
          # included.
          def place_in(frames)
            root = "#{::Rails.root}/"
            frame = frames&.find do |candidate|
              file = (candidate.absolute_path || candidate.path).to_s
              file.start_with?(root) && !file.start_with?("#{root}vendor/")
            end
            "#{(frame.absolute_path || frame.path).delete_prefix(root)}:#{frame.lineno}" if frame
          end
        end
      end
    end
  end
end
