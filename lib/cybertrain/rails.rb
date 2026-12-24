require "active_support"
require "active_support/rails"
require "cybertrain/rails/version"
require "cybertrain/rails/database"
require "cybertrain/rails/configuration"
require "cybertrain/rails/forwarded_session"
require "cybertrain/rails/supervisor"
require "cybertrain/rails/websocket"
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

      def proxy(strip_prefix: nil, etag: false)
        Proxy.new(config: config, supervisor: supervisor, strip_prefix: strip_prefix, etag: etag)
      end

      # The WebSocket connections of this process, whatever route opened
      # them.
      def websocket_relay
        WEBSOCKET_RELAY_LOCK.synchronize { @websocket_relay ||= WebSocket::Relay.new(logger: logger) }
      end

      WEBSOCKET_RELAY_LOCK = Mutex.new
      private_constant :WEBSOCKET_RELAY_LOCK

      # Variables Bundler sets or rewrites when it loads, besides every
      # BUNDLE_* and BUNDLER_* one. (It also puts its own exe directory at
      # the front of PATH and MANPATH, which harms no child: those are left
      # as they are, with whatever the application added since.)
      BUNDLER_VARIABLES = %w[RUBYOPT RUBYLIB GEM_HOME GEM_PATH RB_USER_INSTALL].freeze

      # env for a child that runs the cybertrain CLI, on top of what takes
      # Bundler's variables back out of this process's environment.
      #
      # The CLI is installed with `gem install cybertrain`, beside the
      # application's bundle and not in it. A child of a bundled process
      # (bin/rails) inherits RUBYOPT=-rbundler/setup and BUNDLE_GEMFILE,
      # and RubyGems then refuses to start it: "cybertrain is not currently
      # included in the bundle". The Ruby the CLI starts in its turn (the
      # CRuby preview) must not load the Rails application's bundle either.
      # So the variables Bundler changed go back to what it found
      # (Bundler.unbundled_env; nil unsets one). Only Bundler's own: that
      # is a snapshot from when Bundler loaded, and every other variable
      # keeps the value it has now (one the application set since, in an
      # initializer or from a .env file, reaches the child). Outside a
      # bundle, or in a bundle that holds the cybertrain gem, env is
      # returned as it is.
      def outside_bundle(env = {})
        return env unless bundled_without_cli?

        clean = ::Bundler.unbundled_env
        undo = {}
        (ENV.keys | clean.keys).each do |name|
          next unless BUNDLER_VARIABLES.include?(name) || name.start_with?("BUNDLE_", "BUNDLER_")

          undo[name] = clean[name] unless ENV[name] == clean[name]
        end
        undo.merge(env)
      end

      # Turns Active Record's query cache off for the rest of the running
      # test. Rails (executor_around_test_case) and rspec-rails from 8.1.1
      # run a test in the executor, which turns it on, and a write of
      # cybertrain's, on a connection of its own, does not clear it: the
      # same count before and after a request would answer the same number.
      def read_afresh
        return unless config.routes_enabled? && defined?(::ActiveRecord::Base)

        ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).each(&:disable_query_cache!)
      end

      # Forget the configuration, stop a server this process started and
      # close the WebSocket connections (tests).
      def reset!
        @websocket_relay&.stop
        @websocket_relay = nil
        @supervisor&.stop
        @supervisor = nil
        @config = nil
      end

      private

      def bundled_without_cli?
        return false unless defined?(::Bundler) && ::Bundler.respond_to?(:unbundled_env)
        return false if ENV["BUNDLE_GEMFILE"].to_s.empty?

        !Gem.loaded_specs.key?("cybertrain")
      end

      def logger
        ::Rails.logger if defined?(::Rails.logger)
      end
    end
  end
end

require "cybertrain/rails/in_process"
require "action_dispatch"
ActionDispatch::Routing::Mapper.include(Cybertrain::Rails::Routing)

require "cybertrain/rails/railtie" if defined?(::Rails::Railtie)
