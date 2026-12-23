module Cybertrain
  module Rails
    module RSpec
      # The cybertrain application's route table as specs need it: the path
      # of a controller's action, and the path helpers.
      module Routes
        # name: "" for a route without one; format: whether the path takes an
        # extension (/articles.json).
        Entry = Struct.new(:verb, :pattern, :name, :format, :controller, :action) do
          def segments = pattern.split("/").reject(&:empty?)
          def keys = segments.filter_map { |part| part[1..] if part.start_with?(":", "*") }

          def path(params)
            parts = segments.map do |part|
              next part unless part.start_with?(":", "*")

              value = Routes.text(params.fetch(part[1..]))
              pieces = part.start_with?("*") ? value.split("/") : [value]
              pieces.map { |piece| ERB::Util.url_encode(piece) }.join("/")
            end
            "/#{parts.join("/")}"
          end
        end

        # A line of gen/routes.rb, which has the controller and the action of
        # each route; the router itself only has a block for them.
        LINE = /router\.add_action\("(?<verb>[A-Z]+)",\s*"(?<pattern>[^"]*)",\s*"(?<name>[^"]*)"(?<bare>,\s*false)?\)\s*
                \{\s*\|ctx\|\s*(?<controller>[\w:]+)\.new\(ctx\)\.process\(:"?(?<action>[\w!?]+)"?\)/x

        class << self
          def all
            @all ||= File.read(File.join(Rails.config.root_path.to_s, "gen/routes.rb"), encoding: "UTF-8")
                         .each_line.filter_map { |line| entry(LINE.match(line)) }
          end

          # The route a spec's `get :show, params: { id: 1 }` takes: of those
          # to the action whose path the params can fill, the one that uses
          # the most of them, else the first.
          def find(controller, action, verb, params)
            name = controller.is_a?(String) ? controller : controller_name(controller)
            verb = "GET" if verb == "HEAD"
            to_action = all.select { |route| route.controller == name && route.action == action.to_s }
            # A parameter without a text is a missing one, as it is to Rails.
            given = params.reject { |_, value| text(value).empty? }.keys
            usable = to_action.select { |route| route.verb == verb && (route.keys - given).empty? }
            usable.max_by.with_index { |route, index| [route.keys.size, -index] } ||
              raise(::ActionController::UrlGenerationError, missing(name, action, verb, params, to_action))
          end

          # What a path has for a parameter.
          def text(value) = value.respond_to?(:to_param) ? value.to_param.to_s : value.to_s

          # name_path and name_url of each named route, as the application
          # has them. A route Rails answers itself has its own helper of the
          # same name first (super, or the integration session's and the
          # system test's, which they answer through method_missing); one
          # that only leads to cybertrain has not. A URL has the host the
          # spec's requests go to.
          def helpers
            @helpers ||= Module.new.tap do |mod|
              all.reject { |route| route.name.empty? }.uniq(&:name).each { |route| define_helpers(mod, route) }
            end
          end

          # Whether Rails has a route of this name that is not a `cybertrain`
          # one.
          def rails?(name)
            routes = ::Rails.application.routes
            routes.routes # draws them, if nothing has yet
            route = routes.named_routes[name]
            app = route&.app
            # Behind the route's constraints; an endpoint's own app is itself.
            app = app.app while app.respond_to?(:app) && !app.app.equal?(app)
            !route.nil? && !app.is_a?(Proxy)
          end

          # Where a spec's requests go, as "http://www.example.com".
          def url_root(example, given)
            place = if example.is_a?(ControllerExampleGroup)
                      { protocol: example.request.protocol, host: example.request.host, port: example.request.optional_port }
                    elsif example.respond_to?(:url_options)
                      example.url_options.slice(:protocol, :host, :port)
                    else {}
                    end
            place = place.merge(given)
            place[:host] ? ::ActionDispatch::Http::URL.full_url_for(place) : Cybertrain.url_root
          end

          # The class's name in the application's source, where Rails' own
          # ApplicationController is not in the way.
          def controller_name(controller)
            originals = Cybertrain::Preview::Embedded.renamed.invert
            controller.name.split("::").map { |part| (originals[part.to_sym] || part).to_s }.join("::")
          end

          private

          def entry(match)
            match && Entry.new(match[:verb], match[:pattern], match[:name], match[:bare].nil?, match[:controller],
                               match[:action])
          end

          def missing(name, action, verb, params, routes)
            text = "no route of the cybertrain application (app/ctrain/config/routes.rb) leads #{verb} to " \
                   "#{name}##{action} with params #{params.inspect}"
            return text if routes.empty?

            "#{text}; it has #{routes.map { |route| "#{route.verb} #{route.pattern}" }.join(", ")}"
          end

          def define_helpers(mod, route)
            %w[path url].each do |kind|
              helper = :"#{route.name}_#{kind}"
              generated = ::Gen::UrlHelpers.instance_method(:"#{route.name}_path")
              mod.define_method(helper) do |*args, **options|
                if Routes.rails?(route.name)
                  next super(*args, **options) if defined?(super)
                  next method_missing(helper, *args, **options) if respond_to_missing?(helper, false)

                  next ::Rails.application.routes.url_helpers.public_send(helper, *args, **options)
                end

                # article_path(id: 1), as Rails takes it too.
                given = options.transform_keys(&:to_s)
                keys = route.keys.drop(args.size)
                args += keys.map { |key| given.delete(key) } if (keys - given.keys).empty?
                next generated.bind_call(UrlHost.instance, *args, given) if kind == "path"

                given, place = given.partition { |name, _| !%w[host port protocol].include?(name) }.map(&:to_h)
                root = Routes.url_root(self, place.transform_keys(&:to_sym))
                root + generated.bind_call(UrlHost.instance, *args, given)
              end
            end
          end
        end

        # What the generated helpers are called on.
        class UrlHost
          def self.instance
            @instance ||= new.extend(::Gen::UrlHelpers)
          end
        end
      end
    end
  end
end
