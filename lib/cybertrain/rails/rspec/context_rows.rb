module Cybertrain
  module Rails
    module RSpec
      # The rows written outside the examples, in before(:all), after(:all)
      # and before(:suite) hooks. The clean-up deletes every row, so those of
      # a before(:all) are there for one example only, where rspec-rails'
      # transactions leave them for the whole group: the first group whose
      # next examples miss them is named on stderr. Those of an after(:all)
      # are deleted before the next group.
      module ContextRows
        INSERT = /\A\s*(?:INSERT(?:\s+OR\s+\w+|\s+IGNORE)?|REPLACE)\s+INTO\s+[`"]?(\w+)/i

        # Rows of a table, written by :cybertrain or :rails in a hook of the
        # group, nil for the suite's.
        Rows = Struct.new(:group, :side, :table)

        @rows = []
        @examples = 0
        @started = {}
        @group = nil
        @running = false
        @example_wrote = false
        @warned = false

        class << self
          def install(config)
            InProcess::Isolation.observer = self
            if defined?(::ActiveRecord::Base)
              ::ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| wrote(:rails, payload[:sql].to_s) }
            end
            # Not before: asked for its reporter, RSpec settles which
            # formatter it has.
            config.before(:suite) do
              ::RSpec.configuration.reporter.register_listener(ContextRows, :example_group_started, :example_group_finished)
            end
          end

          # A statement that may leave a row.
          def wrote(side, sql)
            # Another thread (a browser's request) has no current example.
            if @running || ::RSpec.current_example
              @example_wrote = true if side == :cybertrain
            elsif (table = sql[INSERT, 1])
              @rows << Rows.new(@group, side, table)
            end
          end

          # Whether the application wrote in this example, not before it.
          def example_wrote? = @example_wrote

          def example_started
            @examples += 1
            @running = true
            @example_wrote = false
          end

          def example_finished
            @running = false
          end

          def example_group_started(notification)
            @group = notification.group
            @started[@group] = @examples
          end

          # What is there now that an example has run is of after(:all).
          def example_group_finished(notification)
            group = notification.group
            return if @started.delete(group) == @examples

            @rows.reject! { |rows| rows.group.equal?(group) }
            return unless TestHelper.cleanup == :deletion && InProcess::Isolation.wrote?

            lost(rails: Cybertrain::Rails.config.database?)
            RSpec.delete_rows
          end

          # Before the clean-up: every row is about to be deleted, Rails' too
          # with rails.
          def lost(rails: true)
            gone, @rows = @rows.partition { |rows| rails || rows.side == :cybertrain }
            missed = gone.find { |rows| !TestHelper.kept_table?(rows.table) && examples_of(rows.group) > 1 }
            return if missed.nil? || @warned

            @warned = true
            warn "[cybertrain] #{origin(missed)}: every row is deleted after an example, so only the first one finds " \
                 "them. Create them in before(:each), or name tables of reference data in " \
                 "Cybertrain::Rails::TestHelper.keep_tables (only the first group is named)"
          end

          private

          def examples_of(group) = group ? group.descendant_filtered_examples.size : ::RSpec.world.example_count

          def origin(rows)
            return "a hook of the whole suite created rows of #{rows.table}" if rows.group.nil?

            "#{rows.group.description} (#{rows.group.location}) created rows of #{rows.table} in before(:all)"
          end
        end
      end
    end
  end
end
