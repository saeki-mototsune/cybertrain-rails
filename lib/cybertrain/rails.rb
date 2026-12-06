require "active_support"
require "active_support/rails"
require "cybertrain/rails/version"
require "cybertrain/rails/database"
require "cybertrain/rails/configuration"
require "cybertrain/rails/supervisor"
require "cybertrain/rails/proxy"
require "cybertrain/rails/routing"
require "cybertrain/rails/log_subscriber"

module Cybertrain
  # Runs part of a Rails application's requests in a cybertrain application
  # (app/ctrain by default). See README.md.
  module Rails
    class Error < StandardError; end
    # The server did not answer in time (503).
    class Unavailable < Error; end
    # Nothing answered on the server's port, or it closed the connection
    # without a response (502).
    class BadGateway < Error; end

    class << self
      attr_writer :config

      def config
        @config ||= Configuration.new
      end

      def configure
        yield config
      end

      # The one supervisor of this process: every proxy shares it, so one
      # server is started however many routes lead to it.
      def supervisor
        @supervisor ||= Supervisor.new(config, logger: logger)
      end

      def proxy(strip_prefix: nil)
        Proxy.new(config: config, supervisor: supervisor, strip_prefix: strip_prefix)
      end

      # Forget the configuration and stop a server this process started
      # (tests).
      def reset!
        @supervisor&.stop
        @supervisor = nil
        @config = nil
      end

      private

      def logger
        ::Rails.logger if defined?(::Rails.logger)
      end
    end
  end
end

require "action_dispatch"
ActionDispatch::Routing::Mapper.include(Cybertrain::Rails::Routing)

require "cybertrain/rails/railtie" if defined?(::Rails::Railtie)
