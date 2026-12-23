require "active_support"
require "active_support/rails"
require "active_support/notifications"
require "active_support/log_subscriber"

module Cybertrain
  module Rails
    # Writes a line to Rails' log for every request the proxy forwards,
    # beside Rails' own "Started GET" line (a Rack endpoint gets no
    # "Processing by" or "Completed" line of its own):
    #
    #   Proxied GET /articles/1 to cybertrain 127.0.0.1:3100 -> 200 OK in 12.3ms
    #
    # and one when this process starts the server. The events it reads,
    # for an application's own subscribers (APM, metrics):
    #
    # - request.cybertrain: method, path (as Rails received it),
    #   upstream_path (as sent), host, port (both nil with spec_mode
    #   :inprocess), status (nil when there was no response), exception
    #   (Rails' convention). The duration ends when the response's headers
    #   arrive: the body streams after the event (a WebSocket's event has
    #   status 101 and ends with its handshake).
    # - start_server.cybertrain: command, dir, port, pid.
    class LogSubscriber < ActiveSupport::LogSubscriber
      def request(event)
        info do
          payload = event.payload
          status = payload[:status]
          outcome = if status
                      text = Rack::Utils::HTTP_STATUS_CODES[status]
                      text ? "#{status} #{text}" : status.to_s
                    elsif payload[:exception]
                      payload[:exception].first
                    else
                      "no response"
                    end
          where = payload[:port] ? "#{payload[:host]}:#{payload[:port]}" : "in process"
          "  Proxied #{payload[:method]} #{payload[:upstream_path]} to cybertrain " \
            "#{where} -> #{outcome} in #{event.duration.round(1)}ms"
        end
      end

      def start_server(event)
        info do
          payload = event.payload
          "[cybertrain] started #{Array(payload[:command]).join(" ")} in #{payload[:dir]} " \
            "(port #{payload[:port]}, pid #{payload[:pid]})"
        end
      end
    end
  end
end

Cybertrain::Rails::LogSubscriber.attach_to :cybertrain
