require_relative "test_helper"
require "active_support/testing/time_helpers"
require "digest/sha2"

class ProxyTest < Minitest::Test
  include ActiveSupport::Testing::TimeHelpers
  def setup
    @upstream = CybertrainRailsTest::Upstream.new
    @config = CybertrainRailsTest.config_for(@upstream.port)
    @proxy = Cybertrain::Rails::Proxy.new(config: @config)
  end

  def teardown
    @upstream.shutdown
  end

  def call(path, method: "GET", body: nil, headers: {})
    opts = { method: method, "REMOTE_ADDR" => "203.0.113.9" }.merge(headers)
    opts[:input] = body if body
    env = Rack::MockRequest.env_for("http://rails.example:3000#{path}", opts)
    @proxy.call(env)
  end

  def echo(*args, **kw)
    response = call(*args, **kw)
    [response, JSON.parse(CybertrainRailsTest.body_of(response))]
  end

  # `bin/rails routes` prints a Rack endpoint's inspect.
  def test_inspect_names_the_server_only
    assert_equal "cybertrain (127.0.0.1:#{@upstream.port})", @proxy.inspect
    stripped = Cybertrain::Rails::Proxy.new(config: @config, strip_prefix: "/api/v2")
    assert_equal "cybertrain (127.0.0.1:#{@upstream.port}, without /api/v2)", stripped.inspect
  end

  def test_forwards_method_path_query_and_body
    response, seen = echo("/reports/7?x=1&y=2", method: "POST", body: "a=1",
                                                headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" })
    assert_equal 200, response[0]
    assert_equal "POST", seen["method"]
    assert_equal "/reports/7", seen["path"]
    assert_equal "x=1&y=2", seen["query"]
    assert_equal "a=1", seen["body"]
    assert_equal "application/x-www-form-urlencoded", seen["headers"]["content-type"]
    assert_equal "yes", response[1]["x-upstream"]
  end

  def test_sets_forwarded_headers_and_keeps_host
    _response, seen = echo("/x", headers: { "HTTP_X_FORWARDED_FOR" => "198.51.100.1",
                                           "action_dispatch.request_id" => "req-123" })
    headers = seen["headers"]
    assert_equal "rails.example:3000", headers["host"]
    assert_equal "rails.example:3000", headers["x-forwarded-host"]
    assert_equal "http", headers["x-forwarded-proto"]
    assert_equal "198.51.100.1, 203.0.113.9", headers["x-forwarded-for"]
    assert_equal "req-123", headers["x-request-id"]
  end

  def test_host_can_be_the_upstream_address
    @config.preserve_host = false
    _response, seen = echo("/x")
    assert_equal "127.0.0.1:#{@upstream.port}", seen["headers"]["host"]
    assert_equal "rails.example:3000", seen["headers"]["x-forwarded-host"]
  end

  def test_drops_hop_by_hop_request_headers
    _response, seen = echo("/x", headers: { "HTTP_CONNECTION" => "keep-alive, x-secret",
                                           "HTTP_X_SECRET" => "1", "HTTP_TE" => "trailers" })
    refute seen["headers"].key?("x-secret")
    refute seen["headers"].key?("te")
  end

  def test_strip_prefix
    proxy = Cybertrain::Rails::Proxy.new(config: @config, strip_prefix: "/api/v2")
    env = Rack::MockRequest.env_for("http://rails.example/api/v2/items?q=1")
    seen = JSON.parse(CybertrainRailsTest.body_of(proxy.call(env)))
    assert_equal "/items", seen["path"]
    env = Rack::MockRequest.env_for("http://rails.example/api/v2")
    assert_equal "/", JSON.parse(CybertrainRailsTest.body_of(proxy.call(env)))["path"]
    env = Rack::MockRequest.env_for("http://rails.example/api/v20")
    assert_equal "/api/v20", JSON.parse(CybertrainRailsTest.body_of(proxy.call(env)))["path"]
  end

  # button_to's `method: :delete`: a POST that Rack::MethodOverride makes a
  # DELETE, with the form as its body. Net::HTTP has no body for a DELETE, and
  # the server waited for the one its Content-Length announced.
  def test_forwards_the_body_of_a_delete
    %w[DELETE OPTIONS GET].each do |verb|
      _, seen = echo("/articles/1", method: verb, body: "_method=delete&a=1",
                                    headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" })
      assert_equal [verb, "_method=delete&a=1"], seen.values_at("method", "body")
    end
    _, seen = echo("/articles/1", method: "DELETE")
    assert_equal ["DELETE", ""], seen.values_at("method", "body")
  end

  def test_forwards_a_chunked_body_of_a_delete
    env = Rack::MockRequest.env_for("http://rails.example/articles/1", method: "DELETE", input: "a=1",
                                                                       "HTTP_TRANSFER_ENCODING" => "chunked")
    env.delete("CONTENT_LENGTH")
    assert_equal "a=1", JSON.parse(CybertrainRailsTest.body_of(@proxy.call(env)))["body"]
  end

  def test_passes_redirects_through
    response = call("/redirect")
    assert_equal 303, response[0]
    # WEBrick makes the location absolute, from the Host it was sent.
    assert_equal "http://rails.example:3000/articles/1", response[1]["location"]
  end

  def test_keeps_each_set_cookie
    response = call("/cookies")
    cookies = Array(response[1]["set-cookie"]).flat_map { |v| v.split("\n") }
    assert_equal 2, cookies.size
    assert(cookies.any? { |c| c.start_with?("a=1") })
    assert(cookies.any? { |c| c.start_with?("b=2") })
  end

  def test_compressed_body_is_passed_through_unchanged
    response = call("/gzip", headers: { "HTTP_ACCEPT_ENCODING" => "gzip" })
    assert_equal "gzip", response[1]["content-encoding"]
    body = CybertrainRailsTest.body_of(response)
    assert_equal "compressed body", Zlib::GzipReader.new(StringIO.new(body)).read
  end

  def test_streams_chunks_as_they_arrive
    response = call("/stream")
    assert_equal "text/event-stream", response[1]["content-type"]
    refute response[1].key?("transfer-encoding")
    chunks = []
    response[2].each { |chunk| chunks << chunk }
    response[2].close
    assert_equal "data: 0\n\ndata: 1\n\ndata: 2\n\n", chunks.join
    assert_operator chunks.size, :>=, 2, "the body should arrive in pieces, not buffered"
  end

  def test_head_request
    response = call("/x", method: "HEAD")
    assert_equal 200, response[0]
    assert_equal "", CybertrainRailsTest.body_of(response)
  end

  def test_bad_gateway_when_nothing_listens
    config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
    proxy = Cybertrain::Rails::Proxy.new(config: config)
    response = proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))
    assert_equal 502, response[0]
    assert_match(/not answering/, CybertrainRailsTest.body_of(response))
  end

  def test_service_unavailable_when_the_server_does_not_start
    supervisor = Object.new
    def supervisor.ensure_running = raise(Cybertrain::Rails::Unavailable, "did not answer")
    proxy = Cybertrain::Rails::Proxy.new(config: @config, supervisor: supervisor)
    response = proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))
    assert_equal 503, response[0]
  end

  def test_on_unreachable_answers_for_a_server_that_is_down
    config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
    seen = []
    config.on_unreachable = lambda do |env, error|
      seen << [env["PATH_INFO"], error.class]
      [503, { "content-type" => "application/json" }, ['{"error":"unavailable"}']]
    end
    proxy = Cybertrain::Rails::Proxy.new(config: config)
    # Inside Rails too, where the error would otherwise be raised.
    env = Rack::MockRequest.env_for("http://rails.example/x").merge("action_dispatch.show_exceptions" => :all)
    response = proxy.call(env)
    assert_equal 503, response[0]
    assert_equal '{"error":"unavailable"}', CybertrainRailsTest.body_of(response)
    assert_equal [["/x", Cybertrain::Rails::BadGateway]], seen
  end

  # Net::HTTP's own second try of an idempotent request is off: the wait
  # is read_timeout once, and the server sees the request once.
  def test_a_request_that_times_out_is_not_sent_again
    @config.read_timeout = 0.3
    response = call("/slow")
    assert_equal 502, response[0]
    assert_match(/Net::ReadTimeout/, CybertrainRailsTest.body_of(response))
    sleep 0.5 # a second try would have reached the server by now
    assert_equal ["/slow"], Array.new(@upstream.hits.size) { @upstream.hits.pop }
  end

  # The body was read to its end for the server (it came without a
  # Content-Length); the handler, and a Rails route it passes the request
  # on to, read it from the start.
  def test_on_unreachable_gets_the_request_body_from_its_start
    bytes = (0..255).to_a.pack("C*") * 3
    [true, false].each do |with_length|
      config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
      seen = nil
      config.on_unreachable = lambda do |env, _error|
        seen = env["rack.input"].read
        [404, { "x-cascade" => "pass" }, []]
      end
      env = Rack::MockRequest.env_for("http://rails.example/upload", method: "POST", input: StringIO.new(bytes.dup),
                                                                     "CONTENT_TYPE" => "application/octet-stream")
      env.delete("CONTENT_LENGTH") unless with_length
      assert_equal 404, Cybertrain::Rails::Proxy.new(config: config).call(env)[0]
      assert_equal bytes, seen, "with_length: #{with_length}"
      # The handler read it to its end; the next route reads it from the start.
      assert_equal bytes, env["rack.input"].read, "with_length: #{with_length}"
    end
  end

  # Rack 3 allows an input without rewind. The proxy keeps no copy of a
  # body it streams, so such a body is not replayed: the handler is still
  # asked, and reads whatever the failed request left.
  def test_on_unreachable_with_an_input_that_cannot_rewind
    input = Class.new do
      def initialize(bytes) = @io = StringIO.new(bytes)
      def read(*args) = @io.read(*args)
    end.new("a=1")
    config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
    seen = nil
    config.on_unreachable = lambda do |env, _error|
      seen = env["rack.input"].read
      [503, {}, []]
    end
    env = Rack::MockRequest.env_for("http://rails.example/upload", method: "POST", "CONTENT_TYPE" => "text/plain")
    env["rack.input"] = input
    env.delete("CONTENT_LENGTH")
    assert_equal 503, Cybertrain::Rails::Proxy.new(config: config).call(env)[0]
    assert_equal "", seen
  end

  # The same after a timeout, when the server did take the body.
  def test_on_unreachable_gets_the_request_body_after_a_timeout
    @config.read_timeout = 0.3
    seen = nil
    @config.on_unreachable = lambda do |env, error|
      seen = [env["rack.input"].read, error.class]
      [503, {}, []]
    end
    assert_equal 503, call("/slow", method: "POST", body: "a=1")[0]
    assert_equal ["a=1", Cybertrain::Rails::BadGateway], seen
  end

  def test_on_unreachable_returning_nil_leaves_the_error_to_rails
    config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
    config.on_unreachable = ->(_env, _error) { nil }
    proxy = Cybertrain::Rails::Proxy.new(config: config)
    assert_equal 502, proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))[0]
    env = Rack::MockRequest.env_for("http://rails.example/x").merge("action_dispatch.show_exceptions" => :all)
    assert_raises(Cybertrain::Rails::BadGateway) { proxy.call(env) }
  end

  def test_on_unreachable_is_not_asked_about_a_response_the_server_gave
    @config.on_unreachable = ->(_env, _error) { flunk "the server answered" }
    assert_equal 200, call("/x")[0]
  end

  def test_forward_headers_replace_what_the_browser_sent
    @config.forward_headers = {
      "X-User-Id" => ->(request) { request.cookies["uid"] },
      "X-Role" => ->(_request) { nil },
      "X-Static" => "fixed"
    }
    _, seen = echo("/me", headers: { "HTTP_COOKIE" => "uid=7", "HTTP_X_USER_ID" => "1", "HTTP_X_ROLE" => "admin" })
    assert_equal "7", seen["headers"]["x-user-id"]
    assert_nil seen["headers"]["x-role"]
    assert_equal "fixed", seen["headers"]["x-static"]
  end

  def test_forward_headers_refuse_a_line_break
    @config.forward_headers = { "X-User-Id" => ->(_request) { "1\r\nx-admin: 1" } }
    response = call("/me")
    assert_equal 503, response[0]
    assert_match(/line break/, CybertrainRailsTest.body_of(response))
  end

  # CYBERTRAIN_ROUTES=off: the route passes the request on before anything
  # else, the server is never asked.
  def test_routes_off_pass_to_the_next_route
    @config.routes_enabled = false
    supervisor = Object.new
    def supervisor.ensure_running = raise("not asked")
    proxy = Cybertrain::Rails::Proxy.new(config: @config, supervisor: supervisor)
    status, headers, body = proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))
    assert_equal [404, { "x-cascade" => "pass" }, []], [status, headers, body]
    assert_predicate @upstream.hits, :empty?
  end

  def test_routes_enabled_reads_cybertrain_routes
    previous = ENV.fetch("CYBERTRAIN_ROUTES", nil)
    { "off" => false, "0" => false, "false" => false, "OFF" => false, "on" => true, "1" => true, "" => true,
      nil => true }.each do |value, expected|
      ENV["CYBERTRAIN_ROUTES"] = value
      assert_equal expected, Cybertrain::Rails::Configuration.new.routes_enabled?, value.inspect
    end
  ensure
    ENV["CYBERTRAIN_ROUTES"] = previous
  end

  # travel_to and freeze_time move Time.now, not the system clock: the
  # moved time goes upstream, in seconds since the epoch.
  def test_test_clock_sends_the_time_a_test_travelled_to
    @config.test_clock = true
    _response, seen = echo("/x")
    assert_nil seen["headers"]["x-cybertrain-test-time"]
    travel_to(Time.utc(2001, 2, 3, 4, 5, 6)) do
      _response, seen = echo("/x")
      assert_equal Time.utc(2001, 2, 3, 4, 5, 6).to_i.to_s, seen["headers"]["x-cybertrain-test-time"]
    end
    # Less than a second off is the real time; the system clock is stubbed,
    # so where freeze_time truncated the fraction does not matter.
    freeze_time do
      system_clock = Time.now.to_f + 0.99
      @proxy.define_singleton_method(:real_time) { system_clock }
      _response, seen = echo("/x")
      assert_nil seen["headers"]["x-cybertrain-test-time"], "less than a second off is the real time"
      system_clock = Time.now.to_f + 1.01
      _response, seen = echo("/x")
      assert_equal Time.now.to_i.to_s, seen["headers"]["x-cybertrain-test-time"]
    end
  end

  # Rails' default headers (config.default_headers), for the names the
  # server did not send.
  def test_default_headers_fill_in_what_the_server_did_not_send
    @config.default_headers = { "X-Frame-Options" => "DENY", "X-Upstream" => "no", "X-None" => nil }
    response = call("/x")
    assert_equal "DENY", response[1]["x-frame-options"]
    assert_equal "yes", response[1]["x-upstream"]
    refute response[1].key?("x-none")
    refute response[1].key?("X-Frame-Options")
  end

  def test_default_headers_off
    @config.default_headers = false
    response = call("/x")
    refute response[1].key?("x-frame-options")
  end

  # Outside a Rails application true has no headers to add.
  def test_default_headers_of_no_rails_application
    skip "a Rails application is loaded" if defined?(::Rails.application) && ::Rails.application
    assert_equal({}, @config.resolved_default_headers)
  end

  def etag_app(proxy)
    # Rails' order: ConditionalGet outside ETag (no_cache_control "no-cache").
    Rack::MockRequest.new(Rack::ConditionalGet.new(Rack::ETag.new(proxy, "no-cache")))
  end

  def test_etag_gives_the_weak_etag_and_the_304_a_controller_gets
    app = etag_app(Cybertrain::Rails::Proxy.new(config: @config, etag: true))
    response = app.get("/fixed")
    expected = %(W/"#{Digest::SHA256.hexdigest("fixed body")[0, 32]}")
    assert_equal 200, response.status
    assert_equal "fixed body", response.body
    assert_equal expected, response.headers["etag"]
    assert_equal "max-age=0, private, must-revalidate", response.headers["cache-control"]
    fresh = app.get("/fixed", "HTTP_IF_NONE_MATCH" => expected)
    assert_equal 304, fresh.status
    assert_equal "", fresh.body
    assert_equal 200, app.get("/fixed", "HTTP_IF_NONE_MATCH" => 'W/"other"').status
  end

  def test_without_etag_the_body_is_streamed_and_gets_none
    response = call("/fixed")
    assert_kind_of Cybertrain::Rails::Proxy::Body, response[2]
    CybertrainRailsTest.body_of(response)
    plain = etag_app(@proxy).get("/fixed")
    assert_nil plain.headers["etag"]
    assert_equal "no-cache", plain.headers["cache-control"]
  end

  def test_etag_reads_the_body_into_an_array
    proxy = Cybertrain::Rails::Proxy.new(config: @config, etag: true)
    response = proxy.call(Rack::MockRequest.env_for("http://rails.example/fixed"))
    assert_equal ["fixed body"], response[2]
  end

  # Streamed as without etag: a body over the limit, of unknown length, an
  # event stream, or one the server gave its own ETag.
  def test_etag_streams_what_it_should_not_read_whole
    @config.etag_max_bytes = 5
    proxy = Cybertrain::Rails::Proxy.new(config: @config, etag: true)
    %w[/fixed /fixed-chunked /stream /tagged].each do |path|
      @config.etag_max_bytes = 1024 unless path == "/fixed"
      response = proxy.call(Rack::MockRequest.env_for("http://rails.example#{path}"))
      assert_kind_of Cybertrain::Rails::Proxy::Body, response[2], path
      CybertrainRailsTest.body_of(response)
    end
    tagged = etag_app(proxy).get("/tagged")
    assert_equal '"v1"', tagged.headers["etag"]
  end

  def test_a_route_limit_overrides_the_setting
    small = Cybertrain::Rails::Proxy.new(config: @config, etag: 5)
    exact = Cybertrain::Rails::Proxy.new(config: @config, etag: "fixed body".bytesize)
    assert_nil etag_app(small).get("/fixed").headers["etag"]
    refute_nil etag_app(exact).get("/fixed").headers["etag"]
  end

  def test_etag_takes_true_or_a_byte_count
    assert_raises(ArgumentError) { Cybertrain::Rails::Proxy.new(config: @config, etag: "yes") }
    assert_raises(ArgumentError) { Cybertrain::Rails::Proxy.new(config: @config, etag: -1) }
    assert_same @proxy, @proxy.with(etag: false)
    tagged = @proxy.with(etag: true)
    assert tagged.etag
    assert_equal "cybertrain (127.0.0.1:#{@upstream.port}, etag)", tagged.inspect
  end

  def test_test_clock_off_sends_no_time
    travel_to(Time.utc(2001, 2, 3)) do
      _response, seen = echo("/x")
      assert_nil seen["headers"]["x-cybertrain-test-time"]
    end
  end

  def test_a_test_time_the_browser_sent_is_dropped
    [false, true].each do |clock|
      @config.test_clock = clock
      _response, seen = echo("/x", headers: { "HTTP_X_CYBERTRAIN_TEST_TIME" => "1" })
      assert_nil seen["headers"]["x-cybertrain-test-time"], "test_clock: #{clock}"
    end
  end

end
