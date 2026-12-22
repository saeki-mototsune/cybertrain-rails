require_relative "test_helper"
require "openssl"
require "puma"
require "puma/server"
require "puma/minissl"
require "rack/lint"

# WebSocket through the proxy, on a real Puma in this process, against a
# server that speaks raw TCP: the relay reads no frame, so neither do these
# tests.
class WebSocketTest < Minitest::Test
  # The cybertrain server's side: reads a request's head, runs the block
  # registered for its path with the socket and the head, and closes.
  class RawUpstream
    attr_reader :port

    SWITCH = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
             "Sec-WebSocket-Accept: abc=\r\n\r\n".freeze

    def initialize
      @handlers = {}
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @sockets = Queue.new
      @thread = Thread.new { loop { serve(@server.accept) } }
      @thread.report_on_exception = false
    end

    def on(path, &block)
      @handlers[path] = block
    end

    def serve(socket)
      @sockets << socket
      Thread.new do
        head = +""
        head << socket.readpartial(1024) until head.include?("\r\n\r\n")
        @handlers.fetch(head[/\AGET ([^? ]+)/, 1]).call(socket, head)
      rescue IOError, SystemCallError
        nil
      ensure
        socket.close
      end
    end

    def shutdown
      @thread.kill
      @server.close
      @sockets.pop.close until @sockets.empty?
    end
  end

  def setup
    @upstream = RawUpstream.new
    @config = CybertrainRailsTest.config_for(@upstream.port)
    @config.default_headers = false
    @proxy = Cybertrain::Rails::Proxy.new(config: @config)
    @upstream.on("/echo") do |socket, _head|
      socket.write(RawUpstream::SWITCH)
      loop { socket.write(socket.readpartial(65_536)) }
    end
    @clients = []
  end

  def teardown
    @clients.each { |client| client.close unless client.closed? }
    @puma&.stop(true)
    Cybertrain::Rails.reset!
    @upstream.shutdown
  end

  def relay
    Cybertrain::Rails.websocket_relay
  end

  def start_puma(app = @proxy, threads: 1, tls: false)
    @puma = Puma::Server.new(app, nil, { min_threads: threads, max_threads: threads, log_writer: Puma::LogWriter.null })
    listener = tls ? @puma.add_ssl_listener("127.0.0.1", 0, tls_context) : @puma.add_tcp_listener("127.0.0.1", 0)
    @puma.run
    listener.to_io.addr[1]
  end

  def tls_context
    @dir = Dir.mktmpdir
    key = OpenSSL::PKey::RSA.new(2048)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
    cert.public_key = key.public_key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    cert.sign(key, OpenSSL::Digest.new("SHA256"))
    context = Puma::MiniSSL::Context.new
    context.key_pem = key.to_pem
    context.cert_pem = cert.to_pem
    context.verify_mode = Puma::MiniSSL::VERIFY_NONE
    context
  end

  def connect(port)
    client = TCPSocket.new("127.0.0.1", port)
    @clients << client
    client
  end

  def open_websocket(port, path = "/echo", client: connect(port), headers: "")
    client.write("GET #{path} HTTP/1.1\r\nHost: rails.example\r\nConnection: keep-alive, Upgrade\r\n" \
                 "Upgrade: websocket\r\nSec-WebSocket-Version: 13\r\n" \
                 "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n#{headers}\r\n")
    [client, read_head(client)]
  end

  def read_head(client)
    head = +""
    head << read_bytes(client, 1) until head.end_with?("\r\n\r\n")
    head
  end

  # n bytes, or fewer at the end of the stream; fails after 10 seconds.
  def read_bytes(client, count)
    data = "".b
    while data.bytesize < count
      chunk = client.read_nonblock(count - data.bytesize, exception: false)
      if chunk == :wait_readable
        client.to_io.wait_readable(10) or flunk("nothing to read after #{data.bytesize} bytes")
      elsif chunk.nil?
        break
      else
        data << chunk
      end
    end
    data
  end

  def eof?(client)
    read_bytes(client, 1).empty?
  rescue Errno::ECONNRESET
    true
  end

  def wait_until(message = "timed out")
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    until yield
      flunk(message) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.01
    end
  end

  def env_for(path, headers = {})
    Rack::MockRequest.env_for("http://rails.example#{path}",
                              { "HTTP_UPGRADE" => "websocket", "HTTP_CONNECTION" => "Upgrade" }.merge(headers))
  end

  def test_relays_both_ways_and_releases_the_puma_thread
    port = start_puma(threads: 1)
    client, head = open_websocket(port)
    assert_equal RawUpstream::SWITCH, head
    client.write("\x81\x85abcdhello".b)
    assert_equal "\x81\x85abcdhello".b, read_bytes(client, 11)

    # Puma's only thread is free: a second connection opens, and an
    # ordinary request is answered, with the first still open.
    second, = open_websocket(port)
    second.write("two")
    client.write("one")
    assert_equal "two", read_bytes(second, 3)
    assert_equal "one", read_bytes(client, 3)
    assert_equal 2, relay.count
    client.close
    second.close
    wait_until { relay.count.zero? }
  end

  def test_the_handshake_carries_a_forwarded_requests_headers
    seen = Queue.new
    @upstream.on("/feed") do |socket, head|
      seen << head
      socket.write(RawUpstream::SWITCH)
    end
    @config.forward_headers = { "X-User-Id" => ->(_request) { 7 } }
    port = start_puma
    open_websocket(port, "/feed?s=a%20b", headers: "Origin: http://rails.example\r\nCookie: a=1\r\nX-User-Id: 1\r\n" \
                                                   "X-Cybertrain-Test-Time: 1\r\nTE: trailers\r\n")
    lines = seen.pop.split("\r\n")
    assert_equal "GET /feed?s=a%20b HTTP/1.1", lines.first
    headers = lines.drop(1).map { |line| line.split(": ", 2) }
    names = headers.map(&:first)
    assert_equal names.uniq, names
    headers = headers.to_h
    assert_equal "websocket", headers["upgrade"]
    assert_equal "Upgrade", headers["connection"]
    assert_equal "13", headers["sec-websocket-version"]
    assert_equal "dGhlIHNhbXBsZSBub25jZQ==", headers["sec-websocket-key"]
    assert_equal "http://rails.example", headers["origin"]
    assert_equal "a=1", headers["cookie"]
    assert_equal "rails.example", headers["host"]
    assert_equal "rails.example", headers["x-forwarded-host"]
    assert_equal "http", headers["x-forwarded-proto"]
    assert_equal "127.0.0.1", headers["x-forwarded-for"]
    assert_equal "7", headers["x-user-id"]
    refute headers.key?("x-cybertrain-test-time")
    refute headers.key?("te")
  end

  # config.forward_session: signed for the handshake as for any request, and
  # never the browser's own.
  def test_the_handshake_carries_the_forwarded_session
    seen = Queue.new
    @upstream.on("/feed") do |socket, head|
      seen << head
      socket.write(RawUpstream::SWITCH)
    end
    key = "ab" * 32
    @config.define_singleton_method(:forward_session_key) { key }
    @config.forward_session = ["user_id"]
    session = { "user_id" => 7, "other" => "private" }
    port = start_puma(->(env) { @proxy.call(env.merge("rack.session" => session)) })
    forged = "X-Cybertrain-Rails-Session: forged\r\n"
    sent = lambda do
      open_websocket(port, "/feed", headers: forged)
      seen.pop.scan(/^x-cybertrain-rails-session: (.*)\r$/i).flatten
    end

    values = sent.call
    assert_equal 1, values.size
    payload, signature = values.first.split(".")
    assert_equal OpenSSL::HMAC.hexdigest("SHA256", key, payload), signature
    assert_equal({ "user_id" => "7" }, JSON.parse(payload.tr("-_", "+/").unpack1("m"))["session"])

    session.clear
    assert_empty sent.call
  end

  def test_bytes_right_behind_the_101_arrive
    @upstream.on("/eager") do |socket, _head|
      socket.write("#{RawUpstream::SWITCH}first frame")
      socket.write(", second")
    end
    client, head = open_websocket(start_puma, "/eager")
    assert_equal RawUpstream::SWITCH, head
    assert_equal "first frame, second", read_bytes(client, 19)
  end

  def test_an_interim_response_is_skipped_and_a_slow_head_read_whole
    @upstream.on("/slow") do |socket, _head|
      "HTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\n#{RawUpstream::SWITCH}hi".each_char.each_slice(20) do |part|
        socket.write(part.join)
        sleep 0.005
      end
    end
    client, head = open_websocket(start_puma, "/slow")
    assert_equal RawUpstream::SWITCH, head
    assert_equal "hi", read_bytes(client, 2)
  end

  def test_a_refusal_is_an_ordinary_response
    @upstream.on("/refused") do |socket, _head|
      socket.write("HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nSet-Cookie: a=1\r\nConnection: close\r\n" \
                   "Transfer-Encoding: chunked\r\n\r\n4\r\nbad \r\n")
      socket.write("5\r\ntoken\r\n0\r\n\r\n")
    end
    client, head = open_websocket(start_puma, "/refused")
    assert_match(%r{\AHTTP/1\.1 403 Forbidden\r\n}, head)
    assert_match(/^set-cookie: a=1\r$/i, head)
    # The connection is still Puma's, and takes the next request.
    refute_match(/^connection: close/i, head)
    body = +""
    body << read_bytes(client, 1) until body.end_with?("0\r\n\r\n")
    assert_equal "bad token", body.scan(/^(bad |token)\r$/).join
    assert_equal 0, relay.count
    _, head = open_websocket(nil, "/echo", client: client)
    assert_equal RawUpstream::SWITCH, head
  end

  def test_a_refusal_gets_the_default_headers
    @upstream.on("/refused") { |socket, _head| socket.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 2\r\n\r\nno") }
    @config.default_headers = { "X-Frame-Options" => "DENY" }
    response = @proxy.call(env_for("/refused", "rack.hijack" => -> { flunk "hijacked" }))
    assert_equal 403, response[0]
    assert_equal "DENY", response[1]["x-frame-options"]
    assert_equal "no", CybertrainRailsTest.body_of(response)
  end

  def test_half_close_leaves_the_other_way_open
    @upstream.on("/half") do |socket, _head|
      socket.write(RawUpstream::SWITCH)
      got = socket.read
      socket.write("got #{got}, bye")
      socket.close
    end
    client, = open_websocket(start_puma, "/half")
    client.write("all of it")
    client.close_write
    assert_equal "got all of it, bye", read_bytes(client, 100)
    wait_until { relay.count.zero? }
  end

  def test_an_upstream_that_dies_ends_the_browsers_connection
    @upstream.on("/dies") do |socket, _head|
      socket.write("#{RawUpstream::SWITCH}last words")
      socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii")) if socket.readpartial(1) == "r"
      socket.close
    end
    port = start_puma
    %w[r f].each do |how|
      client, = open_websocket(port, "/dies")
      assert_equal "last words", read_bytes(client, 10)
      client.write(how)
      assert eof?(client), "a connection left open after the server's #{how}"
      client.close
    end
    wait_until { relay.count.zero? }
  end

  def test_a_browser_that_resets_ends_the_upstream_connection
    ended = Queue.new
    @upstream.on("/watch") do |socket, _head|
      socket.write(RawUpstream::SWITCH)
      socket.read
    rescue SystemCallError
      nil
    ensure
      ended << true
    end
    client, = open_websocket(start_puma, "/watch")
    client.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
    client.close
    assert ended.pop(timeout: 10), "the server's connection stayed open"
    wait_until { relay.count.zero? }
  end

  # A browser that does not read stops its server's writes, and holds up
  # no other connection; what it was sent arrives whole once it reads.
  def test_a_slow_reader_is_waited_for_without_buffering
    total = 32 * 1024 * 1024
    written = 0
    @upstream.on("/flood") do |socket, _head|
      socket.write(RawUpstream::SWITCH)
      block = Random.new(1).bytes(64 * 1024)
      (total / block.bytesize).times do
        socket.write(block)
        written += block.bytesize
      end
      socket.close
    end
    port = start_puma
    slow, = open_websocket(port, "/flood")
    stopped_at = -1
    wait_until("the server was never held up") do
      before = written
      sleep 0.3
      (stopped_at = written) == before
    end
    assert_operator stopped_at, :<, total
    other, = open_websocket(port)
    other.write("still here")
    assert_equal "still here", read_bytes(other, 10)

    block = Random.new(1).bytes(64 * 1024)
    (total / block.bytesize).times { |i| assert block == read_bytes(slow, block.bytesize), "block #{i} differs" }
    assert eof?(slow)
  end

  def test_a_reader_that_never_reads_is_dropped
    with_stall_timeout(1) do
      @upstream.on("/flood") do |socket, _head|
        socket.write(RawUpstream::SWITCH)
        loop { socket.write("x" * 65_536) }
      end
      _slow, = open_websocket(start_puma, "/flood")
      idle, = open_websocket(@puma.connected_ports.first)
      wait_until("the stalled connection was kept") { relay.count == 1 }
      idle.write("x")
      assert_equal "x", read_bytes(idle, 1)
    end
  end

  # The time that counts is from when one side ended, not from the last
  # byte: a connection may have been idle for hours.
  def test_an_idle_connection_that_half_closes_has_time_to_end
    with_stall_timeout(1.5) do
      @upstream.on("/late") do |socket, _head|
        socket.write(RawUpstream::SWITCH)
        socket.read
        sleep 0.5
        socket.write("late")
        socket.close
      end
      client, = open_websocket(start_puma, "/late")
      sleep 2
      client.close_write
      assert_equal "late", read_bytes(client, 4)
    end
  end

  def with_stall_timeout(seconds)
    websocket = Cybertrain::Rails::WebSocket
    before = websocket::STALL_TIMEOUT
    set = lambda do |value|
      websocket.send(:remove_const, :STALL_TIMEOUT)
      websocket.const_set(:STALL_TIMEOUT, value)
    end
    set.call(seconds)
    yield
  ensure
    set.call(before)
  end

  def test_over_pumas_tls
    port = start_puma(tls: true)
    clients = Array.new(3) do
      context = OpenSSL::SSL::SSLContext.new
      context.verify_mode = OpenSSL::SSL::VERIFY_NONE
      client = OpenSSL::SSL::SSLSocket.new(TCPSocket.new("127.0.0.1", port), context)
      client.sync_close = true
      client.connect
      @clients << client
      _, head = open_websocket(port, client: client)
      assert_equal RawUpstream::SWITCH, head
      client
    end
    data = Random.new(2).bytes(3 * 1024 * 1024)
    clients.each do |client|
      writer = Thread.new { client.write(data) }
      assert data == read_bytes(client, data.bytesize), "bytes differ over TLS"
      writer.join
    end
    clients.each(&:close)
    wait_until { relay.count.zero? }
  end

  def test_an_upstream_that_ends_ends_a_tls_connection
    @upstream.on("/bye") do |socket, _head|
      socket.write("#{RawUpstream::SWITCH}bye")
      socket.close
    end
    port = start_puma(tls: true)
    context = OpenSSL::SSL::SSLContext.new
    context.verify_mode = OpenSSL::SSL::VERIFY_NONE
    context.options |= OpenSSL::SSL::OP_IGNORE_UNEXPECTED_EOF if defined?(OpenSSL::SSL::OP_IGNORE_UNEXPECTED_EOF)
    client = OpenSSL::SSL::SSLSocket.new(TCPSocket.new("127.0.0.1", port), context)
    client.sync_close = true
    client.connect
    @clients << client
    open_websocket(port, "/bye", client: client)
    assert_equal "bye", read_bytes(client, 3)
    assert eof?(client)
  end

  def test_the_maximum
    @config.websocket_max_connections = 2
    port = start_puma
    first, = open_websocket(port)
    open_websocket(port)
    _, head = open_websocket(port)
    assert_match(%r{\AHTTP/1\.1 503 }, head)
    first.close
    wait_until { relay.count == 1 }
    _, head = open_websocket(port)
    assert_match(%r{\AHTTP/1\.1 101 }, head)
    @config.websocket_max_connections = 0
    _, head = open_websocket(port)
    assert_match(%r{\AHTTP/1\.1 503 }, head)
  end

  def test_fifty_idle_connections_take_one_thread
    port = start_puma(threads: 2)
    open_websocket(port)
    threads = -> { Thread.list.count { |t| t.name.to_s.start_with?("cybertrain", "puma") } }
    before = threads.call
    clients = Array.new(49) { open_websocket(port).first }
    assert_equal 50, relay.count
    assert_equal before, threads.call
    clients.each_with_index { |client, i| client.write(format("%03d", i)) }
    clients.each_with_index { |client, i| assert_equal format("%03d", i), read_bytes(client, 3) }
  end

  def test_the_event_has_status_101
    events = []
    subscriber = ActiveSupport::Notifications.subscribe("request.cybertrain") { |event| events << event }
    open_websocket(start_puma)
    wait_until { events.any? }
    assert_equal 101, events.first.payload[:status]
    assert_equal "/echo", events.first.payload[:upstream_path]
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def test_through_middleware
    app = Rack::Lint.new(Rack::ETag.new(Rack::ContentLength.new(Rack::Deflater.new(Rack::Lint.new(@proxy)))))
    client, head = open_websocket(start_puma(app), headers: "Accept-Encoding: gzip\r\n")
    assert_equal RawUpstream::SWITCH, head
    client.write("x")
    assert_equal "x", read_bytes(client, 1)
  end

  def test_a_server_without_hijack
    status, _, body = @proxy.call(env_for("/echo"))
    assert_equal 501, status
    assert_match(/rack\.hijack/, body.first)
    assert_equal 0, relay.count
  end

  def test_an_unreachable_server
    @config.port = CybertrainRailsTest.free_port
    env = env_for("/echo", "rack.hijack" => -> { flunk "hijacked" })
    assert_equal 502, @proxy.call(env)[0]
    assert_equal 0, relay.count
    assert_raises(Cybertrain::Rails::BadGateway) do
      @proxy.call(env.merge("action_dispatch.show_exceptions" => :all))
    end
    @config.on_unreachable = ->(_env, _error) { [404, { "x-cascade" => "pass" }, []] }
    assert_equal "pass", @proxy.call(env)[1]["x-cascade"]
  end

  def test_a_server_that_does_not_answer_the_handshake
    hijack = -> { flunk "hijacked" }
    @upstream.on("/silent") { |_socket, _head| sleep }
    @upstream.on("/closes") { |socket, _head| socket.close }
    @upstream.on("/garbage") { |socket, _head| socket.write("SSH-2.0-OpenSSH\r\n\r\n") }
    @upstream.on("/endless") { |socket, _head| loop { socket.write("x" * 4096) } }
    @config.read_timeout = 0.2
    { "/silent" => "Net::ReadTimeout", "/closes" => "EOFError", "/garbage" => "wrong status line",
      "/endless" => "too large" }.each do |path, message|
      status, _, body = @proxy.call(env_for(path, "rack.hijack" => hijack))
      assert_equal 502, status, path
      assert_match(/#{message}/, body.first)
    end
    assert_equal 0, relay.count
  end

  def test_routes_switched_off
    @config.routes_enabled = false
    response = @proxy.call(env_for("/echo", "rack.hijack" => -> { flunk "hijacked" }))
    assert_equal "pass", response[1]["x-cascade"]
  end

  # Any other Upgrade, and one without what a WebSocket handshake needs,
  # is an ordinary request: the header does not reach the server.
  def test_what_is_not_a_websocket_handshake
    heads = Queue.new
    @upstream.on("/x") do |socket, head|
      heads << head
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
    end
    hijack = { "rack.hijack" => -> { flunk "hijacked" } }
    [{ "HTTP_UPGRADE" => "h2c" }, { "HTTP_UPGRADE" => "websocket, h2c" }, { "HTTP_CONNECTION" => "keep-alive" },
     { "CONTENT_LENGTH" => "5", :input => "hello" }].each do |headers|
      response = @proxy.call(env_for("/x", hijack.merge(headers)))
      assert_equal 200, response[0]
      CybertrainRailsTest.body_of(response)
      refute_match(/^upgrade:/i, heads.pop)
    end
    refute Cybertrain::Rails::WebSocket.request?(env_for("/x", :method => "POST"))
    refute Cybertrain::Rails::WebSocket.request?(env_for("/x", "HTTP_TRANSFER_ENCODING" => "chunked"))
    assert Cybertrain::Rails::WebSocket.request?(env_for("/x", "HTTP_UPGRADE" => "WebSocket",
                                                               "HTTP_CONNECTION" => "keep-alive, upgrade"))
  end

  # A forked child holds copies of the sockets: the browser must see the
  # connection end when this process ends it.
  def test_a_forked_child_does_not_hold_connections_open
    client, = open_websocket(start_puma)
    reader, writer = IO.pipe
    pid = fork do
      writer.write(Cybertrain::Rails.websocket_relay.count.to_s)
      writer.close
      sleep
    end
    writer.close
    assert_equal "0", reader.read
    client.write("parent")
    assert_equal "parent", read_bytes(client, 6)
    relay.stop
    assert eof?(client)
  ensure
    Process.kill("KILL", pid)
    Process.wait(pid)
  end
end
