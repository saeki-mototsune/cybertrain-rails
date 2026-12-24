require "cybertrain/rails/rspec/routes"
require "cybertrain/rails/rspec/controller_client"

module Cybertrain
  module Rails
    module RSpec
      # Controller specs of a cybertrain controller, with config.spec_mode
      # :inprocess: in place of rspec-rails' ControllerExampleGroup, which
      # tests an ActionController class.
      #
      #   RSpec.describe ArticlesController, type: :controller do
      #     it "shows an article" do
      #       get :show, params: { id: create(:article).id }, session: { user_id: 1 }
      #       expect(response).to have_http_status(:ok)
      #       expect(assigns(:article).title).to eq "Hello"
      #       expect(response).to render_template(:show)
      #     end
      #   end
      #
      # The request goes through the application (ControllerClient), so
      # views are always rendered, middleware included, and an exception the
      # controller does not rescue is raised into the example.
      module ControllerExampleGroup
        extend ActiveSupport::Concern
        include ::RSpec::Rails::RailsExampleGroup
        include ::RSpec::Rails::Matchers::RedirectTo
        include ::RSpec::Rails::Matchers::RenderTemplate
        include ::ActionDispatch::TestProcess::FixtureFile
        include ::ActionDispatch::Assertions

        # Prepended to the singleton class of rspec-rails' module. RSpec
        # includes that one into every type: :controller group; for a
        # cybertrain controller this one takes its place, and the group keeps
        # its type, so the application's own helpers for type: :controller
        # are included as before.
        module InPlaceOfRails
          def append_features(base)
            return super unless RSpec.cybertrain_controller?(base)

            base.include(ControllerExampleGroup) unless base < ControllerExampleGroup
          end
        end

        # Prepended to the singleton class of rails-controller-testing's
        # modules: their assigns and render_template read an ActionController.
        module NotForCybertrain
          def append_features(base)
            super unless RSpec.cybertrain_controller?(base)
          end
        end

        def self.install
          ::RSpec::Rails::ControllerExampleGroup.singleton_class.prepend(InPlaceOfRails)
          return unless defined?(::Rails::Controller::Testing)

          %i[TestProcess TemplateAssertions Integration].each do |name|
            ::Rails::Controller::Testing.const_get(name).singleton_class.prepend(NotForCybertrain)
          end
        end

        module ClassMethods
          def controller_class = described_class

          # Views are always rendered: accepted, and changes nothing.
          def render_views(_on = true) = nil
          def render_views? = true

          def controller(*) = RSpec.not_supported("an anonymous controller (controller do ... end)",
                                                    "test a controller of app/ctrain, or the concern through one")
          def routes(*) = RSpec.not_supported("routes { ... }", "the routes are those of app/ctrain/config/routes.rb")
        end

        %w[get post patch put delete head].each do |verb|
          define_method(verb) { |action, **options| process(action, method: verb, **options) }
        end

        # params:, session:, flash:, headers:, format:, as: :json, xhr:,
        # body:, as Rails' controller tests take them (headers: besides
        # `request.headers["X"] = ...`). Answers the response.
        def process(action, method: "GET", **)
          @response = cybertrain_client.call(action, method.to_s.upcase, **)
          @html_document = nil
          response
        ensure
          @request = cybertrain_client.request
        end

        def request = cybertrain_client.request
        def response = cybertrain_client.response
        def controller = cybertrain_client.controller
        def session = cybertrain_client.session
        def flash = cybertrain_client.flash
        def cookies = cybertrain_client.cookies

        # The controller's instance variables, as Rails' `assigns`.
        def assigns(name = nil)
          values = cybertrain_client.assigns
          name ? values[name] : values
        end

        # Exceptions reach the example though the controller rescues them.
        def bypass_rescue
          controller.define_singleton_method(:rescue_with_handler) { |error| raise error }
        end

        # What render_template asks: a name ("show", :show, "articles/show"),
        # a Regexp, nil for none, or layout: / partial: / template:.
        def assert_template(expected = {}, message = nil)
          rendered = cybertrain_client.rendered.map { |name| name.delete_suffix(".erb").delete_suffix(".html") }.uniq
          layouts, templates = rendered.partition { |name| name.start_with?("layouts/") }
          return assert_templates(expected, templates, message) unless expected.is_a?(Hash)

          expected.each do |kind, name|
            case kind.to_sym
            when :layout then assert_layout(name, layouts, message)
            when :template, :partial, :file then assert_templates(name, templates, message)
            else RSpec.not_supported("render_template with #{kind}:")
            end
          end
        end

        # An action of the application, or one of its records, as well as a
        # path.
        def assert_redirected_to(target = {}, ...)
          super(redirect_target(target), ...)
        end

        # For assert_select and have_selector-like matchers.
        def document_root_element = html_document.root

        def html_document
          @html_document ||= ::Rails::Dom::Testing.html_document.parse(response.body)
        end

        private

        def cybertrain_client = @cybertrain_client ||= ControllerClient.new(described_class)

        def redirect_target(target)
          case target
          when Cybertrain::Model
            public_send("#{target.model_name.underscore.tr("/", "_")}_path", target)
          when Hash
            given = target.transform_keys(&:to_s)
            return target unless given.key?("action")

            name = given.key?("controller") ? "#{given["controller"].camelize}Controller" : described_class.name
            params = given.except("action", "controller", "only_path")
            route = Routes.find(name, given["action"], "GET", params)
            query = params.except(*route.keys)
            query.empty? ? route.path(params) : "#{route.path(params)}?#{query.to_query}"
          else target
          end
        end

        def assert_templates(expected, templates, message)
          text = message || "expecting <#{expected.inspect}> but rendering with <#{templates.inspect}>"
          return assert(templates.empty?, text) if expected.nil? || expected == false

          assert(templates.any? { |name| template_match?(expected, name) }, text)
        end

        def template_match?(expected, name)
          return name.match?(expected) if expected.is_a?(Regexp)

          wanted = expected.to_s
          own = wanted.include?("/") ? name : name.split("/").last
          own == wanted || own.start_with?("#{wanted}.")
        end

        def assert_layout(expected, layouts, message)
          text = message || "expecting layout <#{expected.inspect}> but action rendered <#{layouts.inspect}>"
          return assert(layouts.empty?, text) if expected.nil? || expected == false

          wanted = expected.to_s.delete_prefix("layouts/")
          assert(layouts.any? { |name| expected.is_a?(Regexp) ? name.match?(expected) : name == "layouts/#{wanted}" }, text)
        end
      end
    end
  end
end
