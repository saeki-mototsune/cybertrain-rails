require "rspec/rails"
require "cybertrain/rails/test_help"

module Cybertrain
  module Rails
    # RSpec examples that go through cybertrain routes: request, system and
    # feature specs (any type) tagged `cybertrain: true`.
    #
    #   # spec/rails_helper.rb, after require "rspec/rails"
    #   require "cybertrain/rails/rspec"
    #
    #   RSpec.describe "Articles", type: :request, cybertrain: true do
    #     ...
    #   end
    #
    #   # or, leaving the spec files as they are:
    #   RSpec.configure do |config|
    #     config.define_derived_metadata(file_path: %r{/spec/requests/articles}) do |metadata|
    #       metadata[:cybertrain] = true
    #     end
    #   end
    #
    # A tagged example (or every example of a tagged group) starts the
    # server first (TestHelper.start_server, once for the process), runs
    # outside a transaction, so the rows it creates (FactoryBot's
    # included) are committed and the server sees them, and afterwards
    # deletes every row it left (TestHelper.after_test: clean_database!,
    # unless TestHelper.cleanup is nil). Untagged examples keep
    # rspec-rails' transactions.
    #
    # With the routes switched off (CYBERTRAIN_ROUTES=off) the tag changes
    # nothing: the same specs then run against the Rails routes drawn after
    # the cybertrain ones, in transactions.
    #
    # With config.cybertrain.spec_mode = :inprocess the application's own
    # classes are there to be described (`RSpec.describe Article, type:
    # :model`), and a group described by one of them (a model, controller,
    # mailer, job or any other class or module of app/ctrain) is tagged by
    # itself (`cybertrain: false` keeps it from that). A
    # controller's type: :controller specs get ControllerExampleGroup, a
    # helper's type: :helper specs HelperExampleGroup; every spec gets Compatibility and MailAndJobs. An untagged example that wrote
    # through the application is cleaned up after as well, and the first one
    # of a run is named on stderr: its rows were out of rspec-rails'
    # transaction. On a database shared with Rails that transaction is
    # committed when the application first writes, and the example goes on as
    # a tagged one (Isolation.leave_rails_transaction says why).
    module RSpec
      # The types of spec whose subject is what a route answers with, or, for
      # the last two, always Rails'.
      BY_ROUTE = %i[request system feature view routing].freeze

      # Included into tagged groups (and the example of a tagged example).
      #
      # rspec-rails' FixtureSupport sets use_transactional_tests from
      # RSpec.configuration.use_transactional_fixtures when it is included
      # into a group, and ActiveRecord::TestFixtures asks
      # run_in_transaction? before each example and after it. This module
      # is included after FixtureSupport (this file requires rspec/rails
      # first, and RSpec includes modules in the order they were
      # registered), so its included hook overrides the group's setting,
      # and its run_in_transaction? comes first in the ancestors, also for
      # a single tagged example (RSpec includes the module into that
      # example's singleton class, where a class attribute cannot reach).
      module ExampleGroup
        extend ActiveSupport::Concern
        include Redirects

        included do
          if Cybertrain::Rails.config.routes_enabled? && !RSpec.rails_transaction? && respond_to?(:use_transactional_tests=) && !singleton_class?
            self.use_transactional_tests = false
          end
        end

        def run_in_transaction?
          return false if Cybertrain::Rails.config.routes_enabled? && !RSpec.rails_transaction?

          defined?(super) ? super : false
        end
      end

      # rspec/rails, then this file, in rails_helper: the application is
      # loaded by then.
      class << self
        def install(config = ::RSpec.configuration)
          config.include ExampleGroup, cybertrain: true
          install_in_process(config) if in_process?
          config.before(:each, cybertrain: true) do
            Cybertrain::Rails::TestHelper.start_server
            Cybertrain::Rails::TestHelper.read_afresh
          end
          # Last of the after hooks, once Capybara and the example's own hooks
          # are done with the database.
          config.append_after(:each, cybertrain: true) do
            ContextRows.lost if RSpec.context_rows? && Cybertrain::Rails::TestHelper.cleanup == :deletion
            Cybertrain::Rails::TestHelper.after_test
          end
        end

        # Whether a group is of a controller of the application.
        def cybertrain_controller?(group)
          described = group.described_class
          in_process? && described.is_a?(Class) && described < Cybertrain::Controller
        end

        # Whether a class or module is the application's own.
        def moved?(described)
          application_constants(described).any? { |_, value| value.equal?(described) }
        end

        # The application's constants a class or module may be, or be a
        # namesake of, as {name in this process => value}: a renamed one
        # (config.spec_keep_rails) answers `name` as the compiled program has
        # it, which is Rails' here.
        def application_constants(described)
          parts = described.is_a?(Module) ? described.name.to_s.split("::") : []
          renamed = parts.each_index.map { |i| [*parts[0...i], "Cybertrain#{parts[i]}", *parts[(i + 1)..]] }
          [parts, *renamed].reject(&:empty?).map { |path| path.join("::") }.each_with_object({}) do |name, found|
            file = Object.const_defined?(name) && Object.const_source_location(name)&.first
            found[name] = Object.const_get(name) if file && Cybertrain::Preview::Embedded.application_file?(file)
          end
        end

        # A group of a class that stays Rails' although the application has
        # its own (config.spec_keep_rails, ApplicationHelper) tests Rails',
        # and says so once on stderr. Not where the class is not what is
        # tested (a request goes by the routes), nor with `cybertrain: false`.
        def tell_kept(example)
          described = example.metadata[:described_class]
          return if (@told ||= {}).key?(described)
          return if example.metadata[:cybertrain] == false || BY_ROUTE.include?(example.metadata[:type])

          @told[described] = true
          own = application_constants(described)
          return if own.empty? || own.value?(described)

          warn "[cybertrain] #{example.example_group.metadata[:location]} describes Rails' #{described}, not the " \
               "cybertrain application's, which is #{own.keys.first} here: nothing in this group tests that one. " \
               "Describe #{own.keys.first}, or test what moved with request specs (`cybertrain: false` on the group: " \
               "Rails' is meant). Only the first group of each class is named"
        end

        def not_supported(what, hint = nil)
          raise NotSupported, "#{what} is not supported for cybertrain code in this process " \
                              "(config.cybertrain.spec_mode = :inprocess)#{": #{hint}" if hint}"
        end

        # What the running example is told when its type tests Rails' own
        # files alone, and it asks for a controller that moved; nil for the
        # other types.
        def only_rails(controller)
          type = ::RSpec.current_example&.metadata&.fetch(:type, nil)
          tested = { view: "views", routing: "routes" }[type]
          return if tested.nil?

          "a #{type} spec tests Rails' own #{tested}, and #{controller} is the cybertrain application's in this process: " \
            "leave this spec out of the run (config.filter_run_excluding type: :#{type}), and test the page with a " \
            "request or controller spec. With CYBERTRAIN_ROUTES=off it still tests Rails'"
        end

        # Whether Rails keeps the transactions of its own database in a
        # tagged example: when the cybertrain application's code has a
        # transaction of its own, on another database.
        def rails_transaction?
          InProcess.enabled? && TestHelper.cleanup == :transaction && !Cybertrain::Rails.config.database?
        end

        # Whether rows written outside the examples are watched.
        def context_rows? = const_defined?(:ContextRows, false)

        # After every example, once rspec-rails has rolled its transaction
        # back. A tagged one has been cleaned up by then.
        def after_example(example)
          clean_up_untagged(example) if InProcess::Isolation.dirty?
        ensure
          MailAndJobs.clear
          InProcess::Isolation.reset if InProcess.booted?
        end

        # Every row the application wrote, and on a shared database all.
        def delete_rows
          if Cybertrain::Rails.config.database?
            TestHelper.clean_database!
            forget_loaded_fixtures
          end
          InProcess.after_test
        end

        private

        def in_process? = InProcess.enabled? && InProcess.loaded?

        def install_in_process(config)
          %w[routes compatibility mail_and_jobs controller_example_group helper_example_group context_rows].each do |file|
            require "cybertrain/rails/rspec/#{file}"
          end
          Compatibility.install
          MailAndJobs.install
          config.include MailAndJobs::Matchers
          config.include Routes.helpers, cybertrain: true
          ControllerExampleGroup.install
          HelperExampleGroup.install
          InProcess.boot_on_demand!
          InProcess::Isolation.commits = true
          ContextRows.install(config)
          config.before(:suite) { Compatibility.install_for_gems }
          config.define_derived_metadata do |metadata|
            metadata[:cybertrain] = true if !metadata.key?(:cybertrain) && RSpec.moved?(metadata[:described_class])
          end
          # Before the application's own hooks, whose rows belong to the
          # example (TestHelper.cleanup = :transaction).
          config.prepend_before(:each, cybertrain: true) { InProcess.before_test }
          config.around do |example|
            RSpec.tell_kept(example)
            ContextRows.example_started
            example.run
          ensure
            travel_back if is_a?(::ActiveSupport::Testing::TimeHelpers)
            begin
              RSpec.after_example(example)
            ensure
              ContextRows.example_finished
            end
          end
        end

        def clean_up_untagged(example)
          return if TestHelper.cleanup.nil?

          # A tagged one is here when a hook of its own wrote after the clean-up.
          if ContextRows.example_wrote? && !example.metadata[:cybertrain] && !@warned
            @warned = true
            warn "[cybertrain] #{example.location} wrote through the cybertrain application without the tag " \
                 "`cybertrain: true`: its rows are outside rspec-rails' transaction, and were deleted after it with " \
                 "every other row. Tag such specs (only the first is named)"
          end
          ContextRows.lost(rails: Cybertrain::Rails.config.database?)
          delete_rows
        end

        # A transactional group loads its fixtures once: the next example
        # must load the deleted rows again.
        def forget_loaded_fixtures
          return unless defined?(::ActiveRecord::TestFixtures)

          loaded = :@@already_loaded_fixtures
          return unless ::ActiveRecord::TestFixtures.class_variable_defined?(loaded)

          ::ActiveRecord::TestFixtures.class_variable_get(loaded)&.clear
        end
      end

      # Something rspec-rails offers that cybertrain code cannot have.
      class NotSupported < Cybertrain::Rails::Error; end
    end
  end
end

Cybertrain::Rails::RSpec.install
