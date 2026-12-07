module Cybertrain
  module Rails
    # Keeps one cybertrain server running as a child of the current process,
    # starting it again when it exits: what the Puma plugin (puma/plugin/
    # cybertrain.rb) runs in Puma's main process.
    #
    # The command is `bin/rails ctrain:server` by default, which loads the
    # Rails environment for the configuration (port, database, env) and
    # then execs the built binary, so the child is the binary itself.
    class ServerProcess
      # Seconds to wait before starting again after an exit, doubling up to
      # MAX_BACKOFF while the server keeps exiting; back to MIN_BACKOFF once
      # it has run for STABLE seconds.
      MIN_BACKOFF = 1
      MAX_BACKOFF = 30
      STABLE = 60

      attr_reader :pid, :command

      def initialize(command, dir: Dir.pwd, env: {}, log: nil)
        @command = Array(command)
        @dir = dir
        @env = env
        @log = log || ->(message) { warn message }
        @mutex = Mutex.new
        @pid = nil
        @running = false
        @backoff = MIN_BACKOFF
        @started_at = nil
        @restart_at = nil
      end

      def start
        @mutex.synchronize do
          @running = true
          @restart_at = nil
          spawn_child unless alive?
        end
      end

      # Stops the server and keeps it stopped (Puma is stopping or
      # restarting). Puma calls it from a signal handler, where a Mutex
      # cannot be locked: the work runs in a thread of its own.
      def stop(timeout: 10)
        Thread.new { stop_now(timeout) }.join
      end

      private def stop_now(timeout)
        pid = @mutex.synchronize do
          @running = false
          @restart_at = nil
          current = @pid
          @pid = nil
          current
        end
        return unless pid

        @log.call("[cybertrain] stopping the cybertrain server (pid #{pid})")
        signal_group("TERM", pid)
        deadline = monotonic + timeout
        while monotonic < deadline
          return if reaped?(pid)

          sleep 0.05
        end
        signal_group("KILL", pid)
        reaped?(pid, wait: true)
      end

      # One step of the watch: notes an exit of the server and starts it
      # again once its backoff has passed. Returns the seconds until the
      # next step is due.
      def tick
        @mutex.synchronize do
          return 1 unless @running

          if @pid
            return 1 unless reaped?(@pid)

            status = $?
            @backoff = MIN_BACKOFF if monotonic - @started_at.to_f > STABLE
            wait = @backoff
            @backoff = [@backoff * 2, MAX_BACKOFF].min
            @log.call("[cybertrain] the cybertrain server exited (#{describe(status)}); " \
                      "starting it again in #{wait}s")
            @pid = nil
            @restart_at = monotonic + wait
          end

          if @restart_at.nil? || monotonic >= @restart_at
            @restart_at = nil
            spawn_child
            return 1
          end
          [@restart_at - monotonic, 1].min
        end
      end

      # Watches forever (Puma's background thread).
      def monitor
        loop { sleep tick }
      end

      def alive?
        return false unless @pid

        !reaped?(@pid)
      end

      private

      def describe(status)
        return "unknown status" unless status
        return "signal #{status.termsig}" if status.signaled?

        "exit #{status.exitstatus}"
      end

      def spawn_child
        @log.call("[cybertrain] starting #{@command.join(" ")} in #{@dir}")
        @pid = Process.spawn(@env, *@command, chdir: @dir.to_s, pgroup: true)
        @started_at = monotonic
        @pid
      end

      # True once pid has exited (and reaps it).
      def reaped?(pid, wait: false)
        !Process.waitpid(pid, wait ? 0 : Process::WNOHANG).nil?
      rescue Errno::ECHILD
        true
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

      def monotonic
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
