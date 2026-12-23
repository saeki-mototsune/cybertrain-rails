require "net/http"
require "rack"
require "active_support/notifications"

module Cybertrain
  module Rails
    # The Rack endpoint a `cybertrain` route points at: forwards the request
    # to the cybertrain server over HTTP and streams its response back.
    #
    # The path is sent as Rails received it (PATH_INFO), so the cybertrain
    # application's routes are written with the same paths as the Rails
    # routes that lead to them. `strip_prefix:` removes a leading prefix
    # first; cybertrain has no mount point, so the links it writes then lack
    # the prefix (use it for APIs, not pages).
    #
    # Each request is instrumented as request.cybertrain (see
    # LogSubscriber). When the server cannot be reached, inside a Rails
    # application the proxy raises BadGateway (502) or Unavailable (503),
    # so Rails shows them as it shows a controller's errors: the debug page
    # in development, public/502.html or public/503.html in production, and
    # error reporters (config.action_dispatch.rescue_responses maps them).
    # Outside one (a bare Rack stack) it answers a plain-text 502 or 503.
    # config.on_unreachable answers in their place (an API's own JSON
    # error, or X-Cascade: pass to let the next Rails route answer).
    #
    # A WebSocket handshake is made with the server and the connection then
    # relayed (see WebSocket and #open_websocket): on Puma and other
    # servers with Rack's full hijack.
    #
    # With config.routes_enabled off (CYBERTRAIN_ROUTES=off) every request
    # is passed to the next Rails route at once, the server never asked.
    #
    # In a test process with config.spec_mode :inprocess the exchange with
    # the server is a call of the application in this process (InProcess):
    # the headers sent and the ones added are the same.
    #
    # The response gets the headers Rails adds to a controller's
    # (config.default_headers, below what the server sent itself). Its body
    # is streamed, so Rack::ETag, which digests only an Array body, adds no
    # ETag; with `etag:` (a route drawn with `etag: true`) a 200 or 201
    # body of a known length up to config.etag_max_bytes (or the route's
    # own limit) that is not an event stream and carries no ETag or
    # Last-Modified is read whole into an Array first, so Rack::ETag and
    # Rack::ConditionalGet give it the weak ETag and the 304 a controller's
    # response gets.
    class Proxy
      # Hop-by-hop headers (RFC 9110 7.6.1), never forwarded either way
      # (but `upgrade: websocket`, in a WebSocket handshake).
      HOP_BY_HOP = %w[
        connection keep-alive proxy-authenticate proxy-authorization proxy-connection
        te trailer transfer-encoding upgrade
      ].freeze

      METHODS = {
        "GET" => Net::HTTP::Get, "HEAD" => Net::HTTP::Head, "POST" => Net::HTTP::Post,
        "PUT" => Net::HTTP::Put, "PATCH" => Net::HTTP::Patch, "DELETE" => Net::HTTP::Delete,
        "OPTIONS" => Net::HTTP::Options
      }.freeze

      # How many body chunks may wait between the upstream reader and the
      # Rack server writing them to the client.
      QUEUE_DEPTH = 16

      # The header that carries the test clock (config.test_clock).
      TEST_TIME_HEADER = "x-cybertrain-test-time"

      attr_reader :strip_prefix, :etag

      # etag: false (stream every body), true (read a body up to
      # config.etag_max_bytes whole, for Rack::ETag) or a byte count (that
      # limit instead).
      def initialize(config:, supervisor: nil, strip_prefix: nil, etag: false)
        @config = config
        @supervisor = supervisor
        @strip_prefix = normalize_prefix(strip_prefix)
        @etag = normalize_etag(etag)
      end

      # This proxy with another etag setting (a route's own `etag:`).
      def with(etag:)
        etag = normalize_etag(etag)
        return self if etag == @etag

        self.class.new(config: @config, supervisor: @supervisor, strip_prefix: @strip_prefix, etag: etag)
      end

      def call(env)
        # Routes switched off (CYBERTRAIN_ROUTES=off): Rails' router tries
        # the routes drawn after this one.
        return [404, { "x-cascade" => "pass" }, []] unless @config.routes_enabled?

        request_class = METHODS[env["REQUEST_METHOD"]]
        return error(405, "cybertrain-rails does not forward #{env["REQUEST_METHOD"]}") unless request_class

        payload = {
          method: env["REQUEST_METHOD"], path: env["PATH_INFO"].to_s, upstream_path: upstream_path(env),
          host: @config.host, port: @config.port, status: nil
        }
        in_process = InProcess.enabled?
        payload[:host] = payload[:port] = nil if in_process
        ActiveSupport::Notifications.instrument("request.cybertrain", payload) do
          response = begin
            if in_process
              call_application(env)
            else
              @supervisor&.ensure_running
              WebSocket.request?(env) ? open_websocket(env) : forward(env, request_class)
            end
          rescue InProcess::Error => e
            # What the specs' set-up or mode must change: never an answer.
            InProcess.report(e, env)
            raise
          rescue Error => e
            handled = unreachable_response(env, e, payload)
            next handled if handled
            raise if raise_errors?(env)

            error(e.is_a?(BadGateway) ? 502 : 503, e.message)
          end
          payload[:status] = response[0]
          response
        end
      end

      # What `bin/rails routes` prints as the route's endpoint (Rails asks a
      # Rack endpoint for its inspect): the server it forwards to, not the
      # configuration, supervisor and logger this object holds.
      def inspect
        prefix = @strip_prefix ? ", without #{@strip_prefix}" : ""
        etag = @etag ? ", etag" : ""
        "cybertrain (#{@config.host}:#{@config.port}#{prefix}#{etag})"
      end

      # The path the cybertrain server receives, with the query string.
      def upstream_path(env)
        path = env["PATH_INFO"].to_s
        path = "/" if path.empty?
        if @strip_prefix && (path == @strip_prefix || path.start_with?("#{@strip_prefix}/"))
          path = path.delete_prefix(@strip_prefix)
          path = "/#{path}" unless path.start_with?("/")
        end
        query = env["QUERY_STRING"].to_s
        query.empty? ? path : "#{path}?#{query}"
      end

      # The request headers sent upstream, as {name => value}.
      def upstream_headers(env)
        headers = {}
        env.each do |key, value|
          next unless key.start_with?("HTTP_") && value.is_a?(String)
          next if key == "HTTP_VERSION"

          name = key.delete_prefix("HTTP_").downcase.tr("_", "-")
          headers[name] = value
        end
        headers["content-type"] = env["CONTENT_TYPE"] if present?(env["CONTENT_TYPE"])
        headers["content-length"] = env["CONTENT_LENGTH"] if present?(env["CONTENT_LENGTH"])
        drop_hop_by_hop(headers)

        original_host = headers["host"] || "#{env["SERVER_NAME"]}:#{env["SERVER_PORT"]}"
        headers["host"] = @config.preserve_host ? original_host : "#{@config.host}:#{@config.port}"
        headers["x-forwarded-host"] ||= original_host
        headers["x-forwarded-proto"] ||= env["rack.url_scheme"].to_s
        client = env["REMOTE_ADDR"]
        if present?(client)
          previous = headers["x-forwarded-for"]
          headers["x-forwarded-for"] = present?(previous) ? "#{previous}, #{client}" : client
        end
        request_id = env["action_dispatch.request_id"]
        headers["x-request-id"] ||= request_id if present?(request_id)
        add_forward_headers(headers, env)
        add_forwarded_session(headers, env)
        add_test_time(headers)
        headers
      end

      private

      # config.forward_headers: the browser's own headers of those names are
      # dropped, then each callable's value is set.
      def add_forward_headers(headers, env)
        computed = @config.forward_headers
        return if computed.nil? || computed.empty?

        request = rails_request(env)
        computed.each do |name, callable|
          key = name.to_s.downcase
          headers.delete(key)
          value = callable.respond_to?(:call) ? callable.call(request) : callable
          next if value.nil?

          text = value.to_s
          if text.match?(/[\r\n\0]/)
            raise Error, "config.cybertrain.forward_headers[#{name.to_s.inspect}] returned a value with a line break"
          end

          headers[key] = text
        end
      end

      # config.forward_session: the values of Rails' session it names, signed
      # (ForwardedSession). A browser's header of that name never reaches
      # the server, whether or not the setting is used.
      def add_forwarded_session(headers, env)
        headers.delete(ForwardedSession::HEADER)
        return unless @config.forward_session?

        value = ForwardedSession.header_value(@config, rails_request(env))
        headers[ForwardedSession::HEADER] = value if value
      end

      # The test clock: a browser's header of that name never reaches the
      # server; with config.test_clock on and Time.now moved a second or
      # more away from the system clock (ActiveSupport's travel_to and
      # freeze_time stub Time.now, not the system clock), Rails' time is
      # sent, in whole seconds since the epoch.
      def add_test_time(headers)
        headers.delete(TEST_TIME_HEADER)
        return unless @config.test_clock

        now = Time.now
        return if (now.to_f - real_time).abs < 1

        headers[TEST_TIME_HEADER] = now.to_i.to_s
      end

      # The system clock, which travel_to and freeze_time leave alone.
      def real_time
        Process.clock_gettime(Process::CLOCK_REALTIME)
      end

      def rails_request(env)
        if defined?(::ActionDispatch::Request)
          ::ActionDispatch::Request.new(env)
        else
          ::Rack::Request.new(env)
        end
      end

      def forward(env, request_class)
        headers = upstream_headers(env)
        # With no Accept-Encoding of its own, Net::HTTP asks for gzip and
        # inflates the body itself, while the client would still be sent
        # the upstream's Content-Encoding: pass the client's choice through.
        headers["accept-encoding"] ||= "identity"
        request = request_class.new(upstream_path(env), "accept-encoding" => headers["accept-encoding"])
        headers.each { |name, value| request[name] = value }
        attach_body(request, env)

        queue = SizedQueue.new(QUEUE_DEPTH)
        thread = Thread.new { run_upstream(request, queue) }
        thread.report_on_exception = false
        rack_response(queue, thread)
      end

      # forward's counterpart in process. The peer is this process, as it is
      # for the server; the browser's address is in X-Forwarded-For.
      def call_application(env)
        path = upstream_path(env)
        method = env["REQUEST_METHOD"]
        raise InProcess::Error, InProcess.needs_server("#{method} #{path} opens a WebSocket") if WebSocket.request?(env)

        headers = net_http_headers(method, path).merge(upstream_headers(env))
        body = whole_input(env)
        if METHODS[method]::REQUEST_HAS_BODY && (!body.empty? || present?(env["CONTENT_LENGTH"]))
          headers["content-type"] ||= "application/x-www-form-urlencoded"
        end
        headers["content-length"] ||= body.bytesize.to_s unless body.empty?
        status, sent, body = InProcess.call(method, path, headers, body, "127.0.0.1") do |error|
          # As a Rails controller's exception.
          raise error if env.key?("action_dispatch.show_exceptions") && !InProcess.rendered?(env)

          warn "[cybertrain] #{method} #{path} raised, and is answered 500 " \
               "(config.action_dispatch.show_exceptions is :all):\n#{error.full_message(highlight: false, order: :top)}"
        end
        response_headers = rack_headers(sent)
        add_default_headers(response_headers)
        # An Array only where Rack::ETag is to digest it, as from the server.
        [status, response_headers, buffer_for_etag?(status, response_headers) ? body : Chunks.new(body)]
      end

      # The headers Net::HTTP gives a request that lacks them (Accept,
      # User-Agent), and forward's Accept-Encoding.
      def net_http_headers(method, path)
        METHODS[method].new(path, "accept-encoding" => "identity").to_hash.transform_values { |values| values.join(", ") }
      end

      # The request's body, whoever has read it before; back at its start
      # for whoever reads it next.
      def whole_input(env)
        input = env["rack.input"]
        return "".b unless input

        input.rewind if input.respond_to?(:rewind)
        body = input.read.to_s
        input.rewind if input.respond_to?(:rewind)
        body
      end

      # A WebSocket handshake: made with the server first, so what it
      # answers in place of a 101 (a 403, a redirect) goes back as any
      # response does. After a 101 the browser's connection is taken from
      # the Rack server and left to the process's relay thread; this
      # request, and its thread, are done.
      def open_websocket(env)
        hijack = env["rack.hijack"]
        unless hijack.respond_to?(:call)
          return error(501, "cybertrain-rails cannot open a WebSocket: this Rack server does not hand over " \
                            "a connection (rack.hijack), as Puma does")
        end

        relay = Rails.websocket_relay
        unless relay.reserve(@config.websocket_max_connections)
          return error(503, "too many open WebSocket connections (config.cybertrain.websocket_max_connections)")
        end

        begin
          handshake = websocket_handshake(env)
          return websocket_refusal(handshake) unless handshake.switched?

          client = hijack.call
          relay.add(client, handshake.socket, handshake.first_bytes)
          taken = true
          # The Rack server ignores the response of a hijacked connection;
          # the middleware above sees a status without a body. (Action
          # Cable answers -1 here, which Rack::Lint refuses.)
          [101, {}, []]
        ensure
          unless taken
            relay.release
            handshake.close if handshake&.switched?
            WebSocket.close(client) if client
          end
        end
      end

      # The handshake request: the headers of a forwarded request, and the
      # two hop-by-hop ones that ask for the upgrade.
      def websocket_handshake(env)
        headers = upstream_headers(env)
        %w[content-type content-length].each { |name| headers.delete(name) }
        headers["connection"] = "Upgrade"
        headers["upgrade"] = "websocket"
        path = upstream_path(env)
        begin
          WebSocket::Handshake.new(@config, path, headers)
        rescue SystemCallError, SocketError, IOError, Timeout::Error, Net::ProtocolError, Net::HTTPBadResponse => e
          raise BadGateway, "cybertrain is not answering on #{@config.host}:#{@config.port}: #{e.class}: #{e.message}"
        end
      end

      # The server's answer to a handshake it did not take.
      def websocket_refusal(handshake)
        queue = SizedQueue.new(QUEUE_DEPTH)
        thread = Thread.new do
          handshake.response { |response| queue_response(response, queue) }
          queue << [:done, nil]
        rescue StandardError => e
          queue << [:error, e]
        ensure
          handshake.close
        end
        thread.report_on_exception = false
        rack_response(queue, thread)
      end

      # The Rack response of what the thread reading the server's queues.
      def rack_response(queue, thread)
        kind, value = queue.pop
        case kind
        when :response
          status = value.code.to_i
          headers = response_headers(value)
          add_default_headers(headers)
          if buffer_for_etag?(status, headers)
            [status, headers, read_whole_body(queue, thread)]
          else
            [status, headers, Body.new(queue, thread)]
          end
        when :error
          thread.join
          raise BadGateway, "cybertrain is not answering on #{@config.host}:#{@config.port}: " \
                            "#{value.class}: #{value.message}"
        else
          raise BadGateway, "cybertrain closed the connection without a response"
        end
      end

      # config.on_unreachable's answer to a request the server did not
      # take, or nil without one (or when it returns nil). The event then
      # carries the error as Rails' instrumenter would have recorded a
      # raised one, and no status: the log line names the error.
      def unreachable_response(env, error, payload)
        handler = @config.on_unreachable
        return nil unless handler

        # The request's body may have been read for the server (all of it
        # when it came without a Content-Length): back to its start for a
        # handler that reads it, and again after the handler for a Rails
        # route it passes the request on to. An input that cannot rewind
        # (Rack 3 allows one; Puma's and Rails' can) stays where it was
        # read to: the proxy keeps no copy of a body it streams.
        input = env["rack.input"]
        input.rewind if input.respond_to?(:rewind)
        response = handler.call(env, error)
        input.rewind if input.respond_to?(:rewind)
        return nil unless response

        payload[:exception] = [error.class.name, error.message]
        payload[:exception_object] = error
        response
      end

      # Inside a Rails application, whose ShowExceptions middleware renders
      # (or, with show_exceptions = :none, re-raises) what the proxy raises.
      def raise_errors?(env)
        env.key?("action_dispatch.show_exceptions")
      end

      def run_upstream(request, queue)
        http = Net::HTTP.new(@config.host, @config.port)
        http.open_timeout = @config.open_timeout
        http.read_timeout = @config.read_timeout
        # Net::HTTP sends an idempotent request a second time when the
        # first times out or loses its connection. The proxy has its own
        # answer to a server that fails (BadGateway, on_unreachable); a
        # second try would double the wait, and after the response's
        # headers have gone to the client it could not be used anyway.
        http.max_retries = 0
        http.start do
          http.request(request) { |response| queue_response(response, queue) }
        end
        queue << [:done, nil]
      rescue StandardError => e
        queue << [:error, e]
      end

      def queue_response(response, queue)
        queue << [:response, response]
        response.read_body { |chunk| queue << [:chunk, chunk] }
      end

      # Whatever the method: a DELETE has one when it is a form's
      # (button_to's `method: :delete`), and its Content-Length goes on, so the
      # server waits for it. Net::HTTP sends a body it is given with any method.
      def attach_body(request, env)
        input = env["rack.input"]
        length = env["CONTENT_LENGTH"]
        return unless input
        return unless request.request_body_permitted? || length.to_i.positive? || env.key?("HTTP_TRANSFER_ENCODING")

        input.rewind if input.respond_to?(:rewind)
        if present?(length)
          request.body_stream = input
        else
          body = input.read
          request.body = body if body && !body.empty?
          request["content-length"] = body.to_s.bytesize.to_s if body && !body.empty?
        end
      end

      def response_headers(response)
        # The body is re-chunked by the Rack server; a length the upstream
        # sent still matches, since the bytes are passed through unchanged.
        rack_headers(response.each_capitalized_name.to_h { |name| [name.downcase, response.get_fields(name)] })
      end

      # {lowercase name => values} as Rack's headers, without the
      # hop-by-hop ones.
      def rack_headers(fields)
        fields.except(*HOP_BY_HOP).to_h do |name, values|
          next [name, values] if name == "set-cookie" && Proxy.rack3?

          [name, values.join(name == "set-cookie" ? "\n" : ", ")]
        end
      end

      # config.default_headers (Rails' for a controller's response), for
      # each name the server did not send.
      def add_default_headers(headers)
        @config.resolved_default_headers.each do |name, value|
          headers[name] = value unless headers.key?(name)
        end
      end

      # Whether to read the body whole for Rack::ETag: what Rack::ETag
      # would digest (a 200 or 201 without an ETag or Last-Modified of its
      # own), with a Content-Length within the limit, and no event stream.
      # A body of unknown length (chunked) is streamed: it may never end.
      def buffer_for_etag?(status, headers)
        return false unless @etag
        return false unless [200, 201].include?(status)
        return false if headers.key?("etag") || headers.key?("last-modified")
        return false if headers["content-type"].to_s.downcase.start_with?("text/event-stream")

        length = headers["content-length"].to_s
        return false unless length.match?(/\A\d+\z/)

        limit = @etag == true ? @config.etag_max_bytes.to_i : @etag
        length.to_i <= limit
      end

      # The body as an Array of its chunks. A server that fails part way
      # through is a BadGateway, as one that fails before the headers: none
      # of the response has reached the client yet.
      def read_whole_body(queue, thread)
        chunks = []
        loop do
          kind, value = queue.pop
          case kind
          when :chunk then chunks << value
          when :error
            thread.join
            raise BadGateway, "cybertrain failed while sending the response: #{value.class}: #{value.message}"
          else break
          end
        end
        thread.join
        chunks
      end

      def normalize_etag(etag)
        case etag
        when nil, false then false
        when true then true
        when Integer
          raise ArgumentError, "etag: takes true or a byte count, not #{etag}" if etag.negative?

          etag
        else raise ArgumentError, "etag: takes true or a byte count, not #{etag.inspect}"
        end
      end

      def drop_hop_by_hop(headers)
        listed = headers["connection"].to_s.split(",").map { |n| n.strip.downcase }
        (HOP_BY_HOP + listed).each { |name| headers.delete(name) }
      end

      def error(status, message)
        [status, { "content-type" => "text/plain; charset=utf-8" }, ["#{message}\n"]]
      end

      def present?(value)
        !value.nil? && !value.to_s.empty?
      end

      def normalize_prefix(prefix)
        return nil if prefix.nil? || prefix == false

        text = "/#{Routing.trim_slashes(prefix.to_s)}"
        text == "/" ? nil : text
      end

      def self.rack3?
        Gem::Version.new(Rack.release) >= Gem::Version.new("3")
      end

      # A body that is all there, but not an Array: Rack::ETag leaves it, as
      # it leaves a streamed one.
      class Chunks
        def initialize(chunks)
          @chunks = chunks
        end

        def each(&block) = @chunks.each(&block)
      end

      # The response body: chunks the upstream thread reads, handed to the
      # Rack server as they arrive (Server-Sent Events and Turbo Streams
      # flow through). close stops the upstream read when the client goes
      # away first.
      class Body
        def initialize(queue, thread)
          @queue = queue
          @thread = thread
        end

        def each
          loop do
            kind, value = @queue.pop
            case kind
            when :chunk then yield value
            when :error then raise value
            else break
            end
          end
        end

        def close
          @thread.kill if @thread.alive?
          @thread.join
        end
      end
    end
  end
end
