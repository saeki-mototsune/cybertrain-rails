require_relative "test_helper"
require "active_support/testing/time_helpers"

# What the concern asks of cybertrain, as CRuby has it, so this suite runs
# the generated file on the proxy's own output. (Compiled with cybertrain
# itself it is run by hand; see README, "Tests".)
module Cybertrain
  module Crypto
    def self.hmac_hex(key, text) = OpenSSL::HMAC.hexdigest("SHA256", key, text)
    def self.secure_compare(a, b) = a.bytesize == b.bytesize && OpenSSL.fixed_length_secure_compare(a, b)
  end

  module Clock
    def self.real_now = Time.at(Process.clock_gettime(Process::CLOCK_REALTIME))
  end

  module Cast
    def self.hash(value) = value.is_a?(Hash) ? value : {}
    def self.empty_hash = {}

    def self.parse_json(text)
      JSON.parse(text)
    rescue JSON::ParserError
      nil
    end
  end

  class << self
    attr_accessor :logger
  end
end
require "base64"
require "generators/cybertrain/rails_session/templates/rails_session"

class ForwardedSessionTest < Minitest::Test
  include ActiveSupport::Testing::TimeHelpers

  KEY = "ab" * 32
  NAME = Cybertrain::Rails::ForwardedSession::HEADER

  def setup
    @config = CybertrainRailsTest.config_for(1)
    @config.define_singleton_method(:forward_session_key) { KEY }
    @proxy = Cybertrain::Rails::Proxy.new(config: @config)
    @log = StringIO.new
    Cybertrain.logger = Logger.new(@log)
    ENV["CYBERTRAIN_RAILS_SESSION_KEY"] = KEY
  end

  def teardown
    ENV.delete("CYBERTRAIN_RAILS_SESSION_KEY")
  end

  def header(session, extra = {})
    env = Rack::MockRequest.env_for("http://rails.example/x", { "rack.session" => session }.merge(extra))
    @proxy.upstream_headers(env)[NAME]
  end

  def test_the_concern_reads_what_the_proxy_signed
    @config.forward_session = ["user_id", :locale, "admin", "nothing",
                               { "path" => ->(request) { request.path }, "none" => ->(_request) {} }]
    value = header({ "user_id" => 42, "locale" => "日本語", "admin" => true, "secret" => "no" })
    session = RailsSession.read(value)
    assert_equal "42", session["user_id"]
    assert_equal "日本語", session[:locale]
    assert_equal "true", session["admin"]
    assert_equal "/x", session["path"]
    refute session.key?("nothing")
    refute session.key?("none")
    refute session.key?("secret")
    assert_equal "", session["secret"]
    assert_empty @log.string
  end

  # The bytes both sides agree on; a change here breaks every application
  # that holds a copy of the concern.
  def test_the_format_is_fixed
    value = Cybertrain::Rails::ForwardedSession.sign({ "user_id" => "5" }, "test", expires_at: 1_800_000_000)
    assert_equal "eyJleHBpcmVzX2F0IjoxODAwMDAwMDAwLCJzZXNzaW9uIjp7InVzZXJfaWQiOiI1In19." \
                 "#{OpenSSL::HMAC.hexdigest("SHA256", "test", value.split(".").first)}", value
  end

  def test_a_browsers_header_is_dropped
    forged = { "HTTP_X_CYBERTRAIN_RAILS_SESSION" => "forged" }
    assert_nil header({ "user_id" => 1 }, forged)
    @config.forward_session = ["user_id"]
    assert_nil header({}, forged)
    assert_equal "1", RailsSession.read(header({ "user_id" => 1 }, forged))["user_id"]
  end

  def test_a_header_that_is_not_rails_own_is_refused
    @config.forward_session = ["user_id"]
    value = header({ "user_id" => 1 })
    ["A#{value}", "#{value}0", value.sub(".", "-"), value[1..], "x", ".#{"0" * 64}"].each do |bad|
      assert RailsSession.read(bad).empty?, bad
    end
    assert_match(/signature does not match/, @log.string)
    ENV["CYBERTRAIN_RAILS_SESSION_KEY"] = "cd" * 32
    assert RailsSession.read(value).empty?
    ENV.delete("CYBERTRAIN_RAILS_SESSION_KEY")
    assert RailsSession.read(value).empty?
    assert_match(/CYBERTRAIN_RAILS_SESSION_KEY is not set/, @log.string)
    refute_includes @log.string, KEY
    refute_includes @log.string, value
  end

  def test_a_header_expires
    sign = ->(at) { Cybertrain::Rails::ForwardedSession.sign({ "user_id" => "1" }, KEY, expires_at: at) }
    assert RailsSession.read(sign.call(Time.now.to_i - 2)).empty?
    assert_match(/expired/, @log.string)
    refute RailsSession.read(sign.call(Time.now.to_i + 30)).empty?
  end

  # A test's travel_to moves Rails' Time.now, not the expiry.
  def test_travel_to_does_not_expire_the_header
    @config.forward_session = ["user_id"]
    value = travel_to(Time.utc(2020, 1, 1)) { header({ "user_id" => 1 }) }
    assert_equal "1", RailsSession.read(value)["user_id"]
  end

  def test_values_that_are_not_scalars_are_refused
    @config.forward_session = ["value"]
    [[1], { "a" => 1 }, Time.now, Object.new].each do |value|
      error = assert_raises(Cybertrain::Rails::Error) { header({ "value" => value }) }
      assert_match(/"value" is a #{value.class}; only strings/, error.message)
    end
    ["a\0b", "\xff"].each do |text|
      error = assert_raises(Cybertrain::Rails::Error) { header({ "value" => text }) }
      assert_match(/not UTF-8 text, or holds a NUL/, error.message)
    end
  end

  def test_a_header_too_large_is_refused
    @config.forward_session = %w[user_id cart]
    error = assert_raises(Cybertrain::Rails::Error) { header({ "user_id" => 1, "cart" => "x" * 8192 }) }
    assert_match(/header of \d+ bytes \(at most 8192; user_id, cart\)/, error.message)
    refute_includes error.message, "xxx"
  end

  def test_a_setting_of_another_shape_is_refused
    [[1], [{ "user_id" => "5" }]].each do |setting|
      @config.forward_session = setting
      assert_raises(Cybertrain::Rails::Error) { header({}) }
    end
  end

  def test_a_hash_or_one_name_alone_is_taken
    @config.forward_session = { "user_id" => ->(_request) { 7 } }
    assert_equal "7", RailsSession.read(header({}))["user_id"]
    @config.forward_session = "locale"
    assert_equal "ja", RailsSession.read(header({ "locale" => "ja" }))["locale"]
  end

  def test_the_concerns_own_signature_is_the_gems
    value = RailsSession.sign({ "user_id" => "5" })
    payload = JSON.parse(Base64.urlsafe_decode64(value.split(".").first))
    assert_equal Cybertrain::Rails::ForwardedSession.sign({ "user_id" => "5" }, KEY, expires_at: payload["expires_at"]),
                 value
  end
end
