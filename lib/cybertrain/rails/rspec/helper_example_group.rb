require "cybertrain/rails/rspec/controller_client"

module Cybertrain
  module Rails
    module RSpec
      # Helper specs of a module of the cybertrain application, with
      # config.spec_mode :inprocess. rspec-rails' `helper` is an Action View
      # object: a moved helper that still calls `tag.span` or `link_to` as
      # Rails has them would pass on it and fail in every page. Here `helper`
      # is the object the application's views have (gen/helpers.rb), and so
      # are the module's methods called without it.
      module HelperExampleGroup
        extend ActiveSupport::Concern

        # Prepended to the singleton class of rspec-rails' module, which RSpec
        # includes into every type: :helper group.
        module AfterRails
          def append_features(base)
            super
            described = base.described_class
            return if described.is_a?(Class) || base < HelperExampleGroup || !RSpec.moved?(described)

            base.include(HelperExampleGroup, HelperExampleGroup.methods_of(described))
          end
        end

        def self.install
          ::RSpec::Rails::HelperExampleGroup.singleton_class.prepend(AfterRails)
        end

        # `status_badge(article)` in the spec, which Action View's test case
        # answers by including the module into the group.
        def self.methods_of(described)
          Module.new do
            described.public_instance_methods.each do |name|
              define_method(name) { |*args, **options, &block| helper.public_send(name, *args, **options, &block) }
            end
          end
        end

        module ClassMethods
          # What Action View's test case includes into the group.
          def helper_class = nil
        end

        # With a controller that has had no request yet, for the session.
        def helper
          @cybertrain_helper ||= Cybertrain::Views.helpers_builder.call(ControllerClient.new(Cybertrain::Controller).controller)
        end
      end
    end
  end
end
