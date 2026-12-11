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
    module RSpec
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

        included do
          if Cybertrain::Rails.config.routes_enabled? && respond_to?(:use_transactional_tests=) && !singleton_class?
            self.use_transactional_tests = false
          end
        end

        def run_in_transaction?
          return false if Cybertrain::Rails.config.routes_enabled?

          defined?(super) ? super : false
        end
      end

      def self.install(config = ::RSpec.configuration)
        config.include ExampleGroup, cybertrain: true
        config.before(:each, cybertrain: true) { Cybertrain::Rails::TestHelper.start_server }
        # Last of the after hooks, once Capybara and the example's own hooks
        # are done with the database.
        config.append_after(:each, cybertrain: true) { Cybertrain::Rails::TestHelper.after_test }
      end
    end
  end
end

Cybertrain::Rails::RSpec.install
