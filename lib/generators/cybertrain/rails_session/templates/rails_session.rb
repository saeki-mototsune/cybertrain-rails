# What Rails forwarded of its session with this request
# (config.cybertrain.forward_session in Rails' config/initializers/cybertrain.rb).
#
#   class ApplicationController < Cybertrain::Controller
#     include RailsSession
#
#   user_id = rails_session["user_id"]   # "" when Rails sent none
#
# The cybertrain-rails proxy signs the values with a key only it and this
# server know (CYBERTRAIN_RAILS_SESSION_KEY, set by whatever Rails starts the
# server with). A request without the header, with one signed by another key
# or one past its time has an empty rails_session. Read-only: cybertrain has
# its own `session`, and nothing here changes Rails'.
#
# Written by cybertrain-rails (bin/rails generate cybertrain:rails_session).
module RailsSession
  HEADER = "x-cybertrain-rails-session"
  # A signature: "." and the hex HMAC-SHA256.
  SIGNATURE_BYTES = 65

  # The forwarded values, each a String.
  class Values
    def initialize(values)
      @forwarded = values
    end

    # The value named `name`, "" when Rails sent none.
    def [](name)
      (@forwarded[name.to_s] || "").to_s
    end

    def key?(name)
      @forwarded.key?(name.to_s)
    end

    def empty?
      @forwarded.empty?
    end
  end

  def self.key
    ENV["CYBERTRAIN_RAILS_SESSION_KEY"] || ""
  end

  # The values of a header, none unless it is Rails' own and still good.
  def self.read(header)
    text = header.to_s
    return Values.new(RailsSession.no_values) if text.empty?

    problem = RailsSession.problem(text)
    if problem.empty?
      document = RailsSession.document(text)
      # The real clock, as Rails signs by: travel_to moves neither.
      if document["expires_at"].to_s.to_i >= Cybertrain::Clock.real_now.to_i
        return Values.new(RailsSession.texts(Cybertrain::Cast.hash(document["session"])))
      end

      problem = "it has expired"
    end
    Cybertrain.logger.warn("Rails' session refused: #{problem}")
    Values.new(RailsSession.no_values)
  end

  # A header this server would accept, for its own tests:
  #
  #   ENV["CYBERTRAIN_RAILS_SESSION_KEY"] ||= "test"   # test/test_helper.rb
  #   get "/reports", headers: { RailsSession::HEADER => RailsSession.sign({ "user_id" => "5" }) }
  def self.sign(values, lifetime = 60)
    raise ArgumentError, "CYBERTRAIN_RAILS_SESSION_KEY is not set" if RailsSession.key.empty?

    expires_at = Cybertrain::Clock.real_now.to_i + lifetime
    json = JSON.generate({ "expires_at" => expires_at, "session" => values })
    payload = Base64.urlsafe_encode64(json).delete("=")
    "#{payload}.#{Cybertrain::Crypto.hmac_hex(RailsSession.key, payload)}"
  end

  # Why the header is not Rails' own, "" when it is.
  def self.problem(text)
    return "CYBERTRAIN_RAILS_SESSION_KEY is not set" if RailsSession.key.empty?

    size = text.bytesize - SIGNATURE_BYTES
    return "the header is malformed" if size < 1

    expected = ".#{Cybertrain::Crypto.hmac_hex(RailsSession.key, text.byteslice(0, size).to_s)}"
    return "" if Cybertrain::Crypto.secure_compare(expected, text.byteslice(size, SIGNATURE_BYTES).to_s)

    "its signature does not match (is CYBERTRAIN_RAILS_SESSION_KEY the one Rails uses?)"
  end

  # The signed JSON object, {} when it is not one.
  def self.document(text)
    json = Base64.urlsafe_decode64(text.byteslice(0, text.bytesize - SIGNATURE_BYTES).to_s)
    Cybertrain::Cast.hash(Cybertrain::Cast.parse_json(json.force_encoding("UTF-8")))
  rescue ArgumentError
    Cybertrain::Cast.empty_hash
  end

  def self.texts(values)
    out = RailsSession.no_values
    values.each { |name, value| out[name.to_s] = value.to_s }
    out
  end

  # An empty Hash of Strings, typed for the compiler by the pair it had.
  def self.no_values
    out = { "" => "" }
    out.clear
    out
  end

  private

  # Rails' forwarded values: rails_session["user_id"].
  def rails_session
    @rails_session ||= RailsSession.read(request.header(HEADER).to_s)
  end
end
