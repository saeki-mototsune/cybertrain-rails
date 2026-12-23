require "action_dispatch"
require "action_dispatch/testing/test_request"
require "action_dispatch/testing/test_response"
require "rack/test"

module Cybertrain
  module Rails
    module RSpec
      # What a controller spec talks to: one controller of the cybertrain
      # application, called through the whole application (its middleware,
      # route table, before_actions and CSRF check), with the session,
      # cookies and flash kept from one request to the next. The session and
      # the cookies travel as cookies do, sealed with the application's keys,
      # so the action reads what it would read in a browser's request.
      class ControllerClient
        KEY = :cybertrain_rails_controller_client

        # Prepended to Cybertrain::Controller: tells the client of the thread
        # which controller and action answer its request, and raises a
        # client's fault (a missing parameter) that no rescue_from took, as
        # Rails' controller specs do; the framework answers it 400.
        module Watched
          def process(action, ...)
            ControllerClient.current&.answered_by(self, action)
            super
          end

          def rescue_with_handler(error)
            super
            raise error if ControllerClient.current && !error.equal?(@rescued_exception)
          end
        end

        # Prepended to Cybertrain::Controller's singleton class: the instance
        # the spec has already had from `controller`, stubs included, is the
        # one that answers.
        module Prepared
          def new(ctx) = ControllerClient.current&.prepared(self, ctx) || super
        end

        # Prepended to Cybertrain::Template::Engine: which templates a
        # request rendered, but for a mail's.
        module Templates
          def template(name)
            client = ControllerClient.current
            client.rendered.push(name.to_s) if client && !client.mailing
            super
          end
        end

        # Prepended to Cybertrain::Views' singleton class.
        module MailTemplates
          def render_mailer_view(...)
            client = ControllerClient.current
            return super if client.nil?

            begin
              client.mailing = true
              super
            ensure
              client.mailing = false
            end
          end
        end

        class << self
          def current = Thread.current[KEY]

          def install
            return if @installed

            @installed = true
            Cybertrain::Controller.prepend(Watched)
            Cybertrain::Controller.singleton_class.prepend(Prepared)
            Cybertrain::Template::Engine.prepend(Templates)
            Cybertrain::Views.singleton_class.prepend(MailTemplates)
          end

          # The framework's jar, which also says what it holds.
          def jar
            @jar ||= Class.new(Cybertrain::CookieJar) { def pairs = @cookies.dup }
          end
        end

        attr_reader :request, :response, :rendered
        attr_accessor :mailing

        def initialize(controller_class)
          self.class.install
          @controller_class = controller_class
          @request = ::ActionDispatch::TestRequest.create
          @rendered = []
          @cookies = {}
        end

        # Before the first request too, to be stubbed or called.
        def controller = @controller ||= renew(@controller_class.allocate, blank_context)

        # The instance variables the application gave it: a new controller
        # has the framework's.
        def assigns
          own = controller.instance_variables - renew(@controller_class.allocate, blank_context).instance_variables
          own.to_h { |name| [name.to_s.delete_prefix("@"), controller.instance_variable_get(name)] }.with_indifferent_access
        end

        def session = @session ||= Cybertrain::Session.new

        def flash
          Flash.new(@context&.flash || Cybertrain::Flash.new)
        end

        # The application's own cookie jar (signed and encrypted too).
        def cookies
          @jar ||= self.class.jar.new(@cookies, Cybertrain::Response.new,
                                 signed_key: key(Cybertrain::CookieJar::SIGNED_KEY_LABEL),
                                 encrypted_key: key(Cybertrain::CookieJar::ENCRYPTED_KEY_LABEL))
        end

        def call(action, method, params: nil, session: nil, flash: nil, headers: nil, format: nil, as: nil, xhr: false,
                 body: nil)
          raise ArgumentError, "give params: or body:, not both" if params.present? && body

          params = (params || {}).to_h.deep_stringify_keys
          format ||= as || params.delete("format")
          route = Routes.find(@controller_class, action, method, params)
          keep(session, flash)
          own = headers_of(headers, xhr)
          path = route.path(params)
          path = with_format(path, route, format, own) if format
          path, input = with_params(path, method, params.except(*route.keys), as, body, own)
          run(method, path, own, input, action)
        end

        # From Watched and Prepared.
        def answered_by(controller, action)
          return if @answered

          @answered = controller
          @answered_action = action.to_s
        end

        def prepared(klass, ctx)
          renew(@controller, ctx) if @controller && klass == @controller_class
        end

        private

        # Rails clears a controller's instance variables between requests as
        # well.
        def renew(controller, ctx)
          controller.instance_variables.each { |name| controller.remove_instance_variable(name) }
          controller.send(:initialize, ctx)
          controller
        end

        def blank_context
          context = Cybertrain::Context.new(Cybertrain::Request.new("GET", "/", { "host" => @request.host }, "", "127.0.0.1"))
          context.session = session
          context.flash = Cybertrain::Flash.new
          context
        end

        def keep(values, messages)
          values&.each { |name, value| session[name.to_s] = value }
          session.flash_payload = JSON.generate(messages.to_h { |name, text| [name.to_s, text.to_s] }) if messages.present?
        end

        # What the spec set on `request`, then headers:.
        def headers_of(given, xhr)
          env = @request.env
          set = env.select { |name, value| name.start_with?("HTTP_") && value.is_a?(String) && name != "HTTP_COOKIE" }
          own = set.to_h { |name, value| [name.delete_prefix("HTTP_").downcase.tr("_", "-"), value] }
          own["host"] = @request.host_with_port
          if xhr
            own["x-requested-with"] = "XMLHttpRequest"
            own["accept"] ||= [Mime[:js], Mime[:html], Mime[:xml], "text/xml", "*/*"].join(", ")
          end
          given&.each { |name, value| own[name.to_s.delete_prefix("HTTP_").downcase.tr("_", "-")] = value.to_s }
          own
        end

        # In the path, as a link has it; for a route that takes no
        # extension, in Accept.
        def with_format(path, route, format, own)
          return "#{path}.#{format}" if route.format && path != "/"

          type = Mime[format] || raise(ArgumentError, "unknown format: #{format.inspect}")
          own["accept"] = type.to_s
          path
        end

        def with_params(path, method, params, as, body, own)
          return [params.empty? ? path : "#{path}?#{params.to_query}", ""] if %w[GET HEAD].include?(method)
          return [path, typed(own, body.is_a?(String) ? nil : "application/json", body)] if body
          return [path, typed(own, Mime[as].to_s, params.to_json)] if as == :json
          raise ArgumentError, "as: takes :json, not #{as.inspect}" if as && as != :html
          return [path, ""] if params.empty?

          if (multipart = ::Rack::Test::Utils.build_multipart(params))
            return [path, typed(own, "multipart/form-data; boundary=#{::Rack::Test::MULTIPART_BOUNDARY}", multipart)]
          end
          [path, typed(own, "application/x-www-form-urlencoded", params.to_query)]
        end

        def typed(own, type, text)
          own["content-type"] ||= type || @request.env["CONTENT_TYPE"] || "application/x-www-form-urlencoded"
          (text.is_a?(String) ? text : text.to_json).b
        end

        def run(method, path, headers, input, action)
          headers["cookie"] = cookie_header
          headers.delete("cookie") if headers["cookie"].empty?
          headers["content-length"] = input.bytesize.to_s unless input.empty?
          describe_request(method, path, input, headers)
          @rendered = []
          @answered = nil
          Thread.current[KEY] = self
          begin
            status, sent, body = InProcess.call(method, path, headers, input, @request.remote_addr || "127.0.0.1",
                                                 raise_client_faults: true)
          ensure
            Thread.current[KEY] = nil
            keep_controller
          end
          check_action!(action, status)
          keep_cookies(sent.fetch("set-cookie", []))
          @response = test_response(status, sent, body)
        end

        # `request` in the spec, after the request.
        def describe_request(method, path, input, headers)
          path, query = path.split("?", 2)
          env = @request.env
          %w[QUERY_STRING CONTENT_TYPE].each { |name| env.delete(name) }
          env.delete_if { |name, _| name.start_with?("action_dispatch.request.", "rack.request.", "ORIGINAL_") }
          env.merge!("REQUEST_METHOD" => method, "PATH_INFO" => path, "QUERY_STRING" => query.to_s,
                     "rack.input" => StringIO.new(input), "CONTENT_LENGTH" => input.bytesize.to_s)
          env["CONTENT_TYPE"] = headers["content-type"] if headers.key?("content-type")
          @request = ::ActionDispatch::TestRequest.new(env)
        end

        # Nil when the middleware answered (a 403 for a CSRF token).
        def keep_controller
          return if @answered.nil?

          @controller = @answered
          @context = @answered.instance_variable_get(:@ctx)
          @session = @context.session
        end

        # Or the spec would test an action it does not name, or, with a 404
        # of the router's, none.
        def check_action!(action, status)
          return if @answered.nil? && status != 404
          return if @answered.instance_of?(@controller_class) && @answered_action == action.to_s

          reached, why = if @answered.nil?
                           ["no action", "the cybertrain application's router or its middleware answered 404"]
                         else
                           ["#{@answered.class}##{@answered_action}",
                            "another route of the cybertrain application has that path before it"]
                         end
          raise InProcess::Error, "#{@request.request_method} #{@request.fullpath} reached #{reached}, not " \
                                  "#{@controller_class}##{action}: #{why}"
        end

        def test_response(status, sent, body)
          headers = sent.transform_values { |values| values.join("\n") }
          response = ::ActionDispatch::TestResponse.new(status, headers, body)
          response.request = @request
          response
        end

        def cookie_header
          all = cookies.pairs
          all[session_cookie] = Cybertrain::Session.dump(session, key(Cybertrain::SessionStore::SESSION_KEY_LABEL)) \
            unless session.keys.empty?
          all.map { |name, value| "#{name}=#{Cybertrain::Cookies.encoded_value(value)}" }.join("; ")
        end

        def keep_cookies(lines)
          @cookies = cookies.pairs
          @jar = nil
          lines.each do |line|
            pair, *attributes = line.split(";").map(&:strip)
            name, value = Cybertrain::Cookies.parse(pair).first
            next if name.nil? || name == session_cookie

            attributes.any? { |text| text.casecmp?("max-age=0") } ? @cookies.delete(name) : @cookies[name] = value
          end
        end

        def session_cookie = Cybertrain.config.session_cookie_name

        def key(label) = Cybertrain::Crypto.derive_key(Cybertrain.config.resolve_secret!, label)

        # The messages of the action, for this response (flash.now) and the
        # next one alike, as Rails' flash reads in a controller spec.
        class Flash
          def initialize(flash) = @flash = flash

          def [](key)
            name = key.to_s
            @flash.queued_keys.include?(name) ? @flash.queued_value(name) : @flash[name]
          end

          def to_h = keys.to_h { |name| [name, self[name]] }
          alias to_hash to_h

          def keys = @flash.keys | @flash.queued_keys
          def key?(name) = keys.include?(name.to_s)
          def empty? = keys.empty?
          def any? = !empty?
          def now = self
          def each(&) = to_h.each(&)
          def ==(other) = other.respond_to?(:to_h) && to_h == other.to_h.transform_keys(&:to_s)
          def inspect = to_h.inspect
        end
      end
    end
  end
end
