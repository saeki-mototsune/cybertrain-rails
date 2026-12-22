require "json"
require "openssl"

module Cybertrain
  module Rails
    # The part of Rails' session config.forward_session names, sent to the
    # cybertrain server in one signed header, which the RailsSession concern
    # (`bin/rails generate cybertrain:rails_session` writes it into the
    # cybertrain application) reads. One way: nothing cybertrain does
    # changes Rails' session.
    #
    # The header is "PAYLOAD.SIGNATURE": PAYLOAD is URL-safe Base64
    # (unpadded) of {"expires_at":SECONDS,"session":{NAME:TEXT,...}}, and
    # SIGNATURE the hex HMAC-SHA256 of PAYLOAD under
    # Configuration#forward_session_key. Signed, not encrypted: whoever
    # sees the traffic between the two servers reads the values.
    #
    # Beside config.forward_headers, which sends plain values: those can be
    # trusted only while nothing but Rails reaches the cybertrain port (a
    # front proxy that routes a stream straight there passes a browser's own
    # X-User-Id on), and each one needs a name and a callable.
    #
    # cybertrain does not open Rails' session cookie itself. It would need a
    # key that can also write sessions, would have to follow Rails' salts,
    # serializers and rotations through each release, would work for the
    # cookie store only, and would see the whole session.
    module ForwardedSession
      HEADER = "x-cybertrain-rails-session"
      # The variable that carries the key to the cybertrain server.
      KEY_VARIABLE = "CYBERTRAIN_RAILS_SESSION_KEY"
      # Seconds a header is good for: it is made for one request, and read
      # when that request starts.
      LIFETIME = 60
      # The largest header sent. cybertrain takes 64 KiB of request line
      # and headers together, the browser's cookies among them.
      MAX_BYTES = 8192

      module_function

      # The header's value for `request`, or nil when Rails has none of the
      # values (a visitor without a session). `now` is the system clock's
      # (travel_to does not move it, and the reader uses its own).
      def header_value(config, request, now: Process.clock_gettime(Process::CLOCK_REALTIME, :second))
        values = values_for(config.forward_session, request)
        return nil if values.empty?

        value = sign(values, config.forward_session_key, expires_at: now + LIFETIME)
        return value if value.bytesize <= MAX_BYTES

        raise Error, "config.cybertrain.forward_session makes a header of #{value.bytesize} bytes " \
                     "(at most #{MAX_BYTES}; #{values.keys.join(", ")}): forward an id and look the rest up in cybertrain"
      end

      # {name => text}. Reading the session loads it if the browser has
      # one, and never starts one.
      def values_for(setting, request)
        entries(setting).each_with_object({}) do |(name, callable), result|
          value = callable ? callable.call(request) : request.session[name]
          result[name] = text_of(name, value) unless value.nil?
        end
      end

      # The setting as {name => nil (the session's value) or a callable}.
      def entries(setting)
        list = setting.is_a?(Array) ? setting : [setting]
        list.compact.each_with_object({}) do |entry, result|
          case entry
          when String, Symbol then result[entry.to_s] = nil
          when Hash
            entry.each do |name, callable|
              unless callable.respond_to?(:call)
                raise Error, "config.cybertrain.forward_session[#{name.to_s.inspect}] must be a callable " \
                             "given the request, not #{callable.class}"
              end
              result[name.to_s] = callable
            end
          else
            raise Error, "config.cybertrain.forward_session takes session keys and {name => callable}, " \
                         "not #{entry.class}"
          end
        end
      end

      # One value as text: a String, Symbol, number, true or false. Others
      # are refused rather than guessed at: cybertrain would have to parse
      # whatever to_s made of an Array or a Time.
      def text_of(name, value)
        case value
        when String, Symbol, Integer, Float, true, false
          text = value.to_s.dup.force_encoding(Encoding::UTF_8)
          return text if text.valid_encoding? && !text.include?("\0")

          raise Error, "config.cybertrain.forward_session: #{name.inspect} is not UTF-8 text, or holds a NUL"
        else
          raise Error, "config.cybertrain.forward_session: #{name.inspect} is a #{value.class}; only strings, " \
                       "numbers, true and false are sent. Compute one: { #{name.inspect} => ->(request) { ... } }"
        end
      end

      def sign(values, key, expires_at:)
        json = JSON.generate("expires_at" => expires_at, "session" => values)
        payload = [json].pack("m0").tr("+/", "-_").delete("=")
        "#{payload}.#{OpenSSL::HMAC.hexdigest("SHA256", key, payload)}"
      end
    end
  end
end
