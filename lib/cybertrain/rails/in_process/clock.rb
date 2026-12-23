module Cybertrain
  module Rails
    module InProcess
      # The application's clock (Cybertrain::Clock, which its Time.now and
      # Time.current read) follows the process's Time.now, so travel_to,
      # freeze_time and anything else that replaces Time.now moves both, and
      # nothing is left to put back when it stops: the application has no
      # travelled time of its own. A request that carries its time in
      # X-Cybertrain-Test-Time, or code that moves Cybertrain::Clock itself,
      # still holds the clock while it does.
      #
      # Prepended to Cybertrain::Clock's singleton class once the framework
      # is loaded.
      module FollowedClock
        def now
          return super if held?

          micros = now_micros
          Time.at(micros / 1_000_000, micros % 1_000_000).utc
        end

        def now_micros
          return super if held?

          time = ::Time.now
          (time.to_i * 1_000_000) + time.usec
        end

        # Rails' travel counts as one: the database server's clock
        # (Cybertrain::SharedClock) is not asked then.
        def travelling? = held? || (now_micros - real_now_micros).abs >= 1_000_000

        def travelled_micros
          return super if held? || !travelling?

          now_micros
        end

        private

        # @travelling: the clock was moved by its own methods.
        def held? = @travelling
      end
    end
  end
end
