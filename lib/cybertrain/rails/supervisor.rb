require "socket"
require "active_support/notifications"

module Cybertrain
  module Rails
    # Starts the cybertrain server when the proxy finds nothing listening on
    # the configured port, and stops it when this process exits. Used in
    # development (Configuration#spawn?); in production the server is a
    # process of its own (`bin/rails ctrain:server`).
    #
    # The server is started on the first request that needs it, not when
    # Rails boots, so `rails console`, rake tasks and the asset pipeline do
    # not start one. Several Rails processes (Puma workers) may race to
    # start it: the loser's server fails to bind and exits, and the loser
    # then waits for the winner's port like anyone else.
    class Supervisor
      attr_reader :pid

      def initialize(config, logger: nil)
        @config = config
        @logger = logger
        @mutex = Mutex.new
        @pid = nil
        @at_exit = false
      end

      # Returns once something answers on host:port, starting the server
      # first when nothing does and spawning is on. Raises Unavailable when
      # it does not answer within boot_timeout.
      def ensure_running
        return if reachable?
        return unless @config.spawn?

        @mutex.synchronize do
          return if reachable?

          start unless alive?
          wait_until_reachable
        end
      end

      def reachable?
        Socket.tcp(@config.host, @config.port, connect_timeout: 0.5).close
        true
      rescue SystemCallError, SocketError, IOError
        false
      end

      def alive?
        return false unless @pid

        Process.waitpid(@pid, Process::WNOHANG).nil?
      rescue Errno::ECHILD
        false
      end

      def start
        root = @config.root_path
        raise Error, "#{root} is missing: create it with `bin/rails generate cybertrain:install`" unless root.directory?

        command = @config.server_command
        dir = @config.server_dir
        payload = { command: command, dir: dir.to_s, port: @config.port, pid: nil }
        ActiveSupport::Notifications.instrument("start_server.cybertrain", payload) do
          # A process group of its own, so stop reaches what it starts (the
          # development server runs the preview and the compiled binary as
          # children).
          @pid = Process.spawn(Rails.outside_bundle(@config.server_env), *command, chdir: dir.to_s, pgroup: true)
          payload[:pid] = @pid
        end
        install_at_exit
        @pid
      end

      def stop(timeout: 5)
        pid = @pid
        return unless pid

        @pid = nil
        signal_group("TERM", pid)
        deadline = monotonic + timeout
        while monotonic < deadline
          return if Process.waitpid(pid, Process::WNOHANG)

          sleep 0.05
        end
        signal_group("KILL", pid)
        Process.waitpid(pid)
      rescue Errno::ECHILD, Errno::ESRCH
        nil
      end

      private

      def wait_until_reachable
        deadline = monotonic + @config.boot_timeout
        until reachable?
          if monotonic > deadline
            raise Unavailable, "cybertrain did not answer on #{@config.host}:#{@config.port} " \
                               "within #{@config.boot_timeout}s"
          end
          sleep 0.1
        end
      end

      def signal_group(signal, pid)
        Process.kill(signal, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        begin
          Process.kill(signal, pid)
        rescue Errno::ESRCH
          nil
        end
      end

      def install_at_exit
        return if @at_exit

        @at_exit = true
        owner = Process.pid
        at_exit { stop if Process.pid == owner }
      end

      def monotonic
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
