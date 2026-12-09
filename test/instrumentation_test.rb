require_relative "test_helper"

class InstrumentationTest < Minitest::Test
  def setup
    @upstream = CybertrainRailsTest::Upstream.new
    @config = CybertrainRailsTest.config_for(@upstream.port)
    @events = []
    @subscriber = ActiveSupport::Notifications.subscribe(/\.cybertrain\z/) do |event|
      @events << event
    end
  end

  def teardown
    ActiveSupport::Notifications.unsubscribe(@subscriber)
    @upstream.shutdown
  end

  def test_request_event
    proxy = Cybertrain::Rails::Proxy.new(config: @config, strip_prefix: "/api")
    response = proxy.call(Rack::MockRequest.env_for("http://rails.example/api/items?x=1"))
    CybertrainRailsTest.body_of(response)
    event = @events.find { |e| e.name == "request.cybertrain" }
    assert_equal "GET", event.payload[:method]
    assert_equal "/api/items", event.payload[:path]
    assert_equal "/items?x=1", event.payload[:upstream_path]
    assert_equal @upstream.port, event.payload[:port]
    assert_equal 200, event.payload[:status]
  end

  def test_request_event_without_a_response
    @config.port = CybertrainRailsTest.free_port
    response = Cybertrain::Rails::Proxy.new(config: @config).call(Rack::MockRequest.env_for("/x"))
    assert_equal 502, response[0]
    assert_equal 502, @events.last.payload[:status]
  end

  def test_errors_are_raised_inside_rails
    @config.port = CybertrainRailsTest.free_port
    env = Rack::MockRequest.env_for("/x").merge("action_dispatch.show_exceptions" => :all)
    assert_raises(Cybertrain::Rails::BadGateway) { Cybertrain::Rails::Proxy.new(config: @config).call(env) }
    assert_equal "Cybertrain::Rails::BadGateway", @events.last.payload[:exception].first
  end

  def test_request_event_of_a_handled_failure
    @config.port = CybertrainRailsTest.free_port
    @config.on_unreachable = ->(_env, _error) { [404, { "x-cascade" => "pass" }, []] }
    Cybertrain::Rails::Proxy.new(config: @config).call(Rack::MockRequest.env_for("/x"))
    payload = @events.last.payload
    assert_nil payload[:status]
    assert_equal "Cybertrain::Rails::BadGateway", payload[:exception].first
    assert_kind_of Cybertrain::Rails::BadGateway, payload[:exception_object]
  end

  def test_log_lines
    log = StringIO.new
    subscriber = Cybertrain::Rails::LogSubscriber.new
    subscriber.define_singleton_method(:logger) { Logger.new(log) }
    request = ActiveSupport::Notifications::Event.new(
      "request.cybertrain", 0, 0.0123, "1",
      { method: "POST", upstream_path: "/a?b=1", host: "127.0.0.1", port: 3100, status: 201 }
    )
    subscriber.request(request)
    started = ActiveSupport::Notifications::Event.new(
      "start_server.cybertrain", 0, 0, "2",
      { command: %w[cybertrain server 3100], dir: "/app/ctrain", port: 3100, pid: 42 }
    )
    subscriber.start_server(started)
    assert_match(%r{Proxied POST /a\?b=1 to cybertrain 127\.0\.0\.1:3100 -> 201 Created in [\d.]+ms}, log.string)
    assert_match(%r{\[cybertrain\] started cybertrain server 3100 in /app/ctrain \(port 3100, pid 42\)}, log.string)
  end
end
