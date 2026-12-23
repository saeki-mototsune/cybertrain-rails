module Cybertrain
  module Rails
    module InProcess
      # One request run by the application in this process, answered as the
      # server's HTTP layer (spinel-http) would have sent it: its default
      # headers, no body for HEAD, 204 and 304, 400 for a client's fault,
      # 500 for the application's.
      class Exchange
        BODYLESS = [204, 304].freeze

        def initialize(app, request, raise_client_faults: false)
          @app = app
          @request = request
          @raised_from = raise_client_faults ? 400 : 500
        end

        # Yields what the application raised, before the 500.
        def run(&on_error)
          clock_moved? ? CLOCK_LOCK.synchronize { answer(&on_error) } : answer(&on_error)
        end

        private

        def clock_moved? = @request.headers.key?("x-cybertrain-test-time")

        def answer
          context = Cybertrain::Context.new(@request)
          @app.call(context)
          sent(context.response)
        rescue InProcess::Error
          raise
        rescue StandardError => e
          status = Cybertrain::ClientError.status_for(e)
          yield e if status >= @raised_from
          failure(status)
        end

        def failure(status)
          response = Cybertrain::Response.new
          response.reset_to(status)
          response.set_header("X-Request-Id", @request.request_id) unless @request.request_id.empty?
          sent(response)
        end

        # The head is read back from the text the server would write: every
        # rule about a response's headers is in there.
        def sent(response)
          refuse_live_connection(response)
          writer = response.body_writer
          head = writer ? response.to_http_head(false) : response.to_http(true)
          [response.status, fields(head), body_of(response, writer)]
        end

        def refuse_live_connection(response)
          request = "#{@request.method} #{@request.path}"
          raise Error, InProcess.needs_server("#{request} opens a WebSocket") if response.upgrade?
          return unless response.streaming? && response.header("Content-Type").to_s.start_with?("text/event-stream")

          raise Error, InProcess.needs_server("#{request} answers with an event stream")
        end

        def fields(head)
          head.split("\r\n").drop(1).each_with_object({}) do |line, result|
            name, value = line.split(": ", 2)
            (result[name.downcase] ||= []) << value.to_s
          end
        end

        def body_of(response, writer)
          return [] if @request.head? || BODYLESS.include?(response.status)
          return [response.body.b] unless writer

          sink = Exchange.sink
          Cybertrain::BodyWriter.write_scoped(writer, sink, response.body_log_context)
          [sink.text]
        end

        # What a streamed body (a file, a CSV) is written to in place of a
        # socket: a client that takes everything and never goes away. Made
        # once the framework, whose class it extends, is loaded.
        def self.sink
          @sink ||= Class.new(Cybertrain::Sink) do
            attr_reader :text

            def initialize
              super(nil, false)
              @text = "".b
            end

            def write(bytes)
              @text << bytes.to_s.b
              nil
            end

            def closed? = false

            def wait_closed(seconds)
              sleep(seconds)
              false
            end
          end
          @sink.new
        end
      end
    end
  end
end
