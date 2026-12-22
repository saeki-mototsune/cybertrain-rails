require_relative "test_helper"
require "tmpdir"

# WebSocket through a whole Rails application, on Puma as a deployed one
# runs: two forked workers, the application loaded
# before the fork, one thread each.
class WebSocketPumaTest < Minitest::Test
  APP = File.expand_path("fixtures/rails_app", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @upstream = TCPServer.new("127.0.0.1", 0)
    @accepting = Thread.new { loop { echo(@upstream.accept) } }
    @accepting.report_on_exception = false
    @port = CybertrainRailsTest.free_port
    @log = File.join(@dir, "puma.log")
    @rails_log = File.join(@dir, "rails.log")
    @clients = []
    File.write(File.join(@dir, "config.ru"), <<~RUBY)
      require #{File.join(APP, "config/application").inspect}
      Rails.application.config.logger = Logger.new(#{@rails_log.inspect})
      Rails.application.initialize!
      run Rails.application
    RUBY
  end

  def teardown
    @clients.each(&:close)
    if @puma
      Process.kill("KILL", @puma)
      Process.wait(@puma)
    end
    @accepting.kill
    @upstream.close
    FileUtils.rm_rf(@dir)
  end

  def echo(socket)
    Thread.new do
      head = +""
      head << socket.readpartial(1024) until head.end_with?("\r\n\r\n")
      socket.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
      loop { socket.write(socket.readpartial(1024)) }
    rescue IOError, SystemCallError
      nil
    ensure
      socket.close
    end
  end

  def start_puma
    env = { "FAKE_CLI" => "true", "CTRAIN_PORT" => @upstream.addr[1].to_s, "RAILS_ENV" => "development",
            "DB_PATH" => File.join(@dir, "development.sqlite3"),
            "RUBYOPT" => "-W0 -I#{LIB}" }
    @puma = Process.spawn(env, RbConfig.ruby, Gem.bin_path("puma", "puma"), "-w", "2", "--preload", "-t", "1:1",
                          "-b", "tcp://127.0.0.1:#{@port}", "config.ru", chdir: @dir, out: @log, err: %i[child out])
    wait_for { File.binread(@log).scan(/Worker \d.* booted/).size == 2 }
  end

  def wait_for
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    until yield
      flunk "timed out: #{File.binread(@log)}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.05
    end
  end

  def get(path, headers = "")
    client = TCPSocket.new("127.0.0.1", @port)
    client.timeout = 10
    @clients << client
    client.write("GET #{path} HTTP/1.1\r\nHost: rails.example\r\n#{headers}\r\n")
    head = +""
    head << client.readpartial(1) until head.end_with?("\r\n\r\n")
    [client, head]
  end

  def test_open_connections_leave_the_workers_free_and_do_not_hold_up_the_stop
    start_puma
    # More connections than the two workers have threads.
    clients = Array.new(6) do |i|
      client, head = get("/ctrain/feed?n=#{i}", "Connection: Upgrade\r\nUpgrade: websocket\r\n")
      assert_match(/\AHTTP\/1\.1 101 /, head)
      client
    end
    _, head = get("/hello", "Connection: close\r\n")
    assert_match(/\AHTTP\/1\.1 200 /, head)
    clients.each_with_index { |client, i| client.write("frame #{i}") }
    clients.each_with_index { |client, i| assert_equal "frame #{i}", client.readpartial(100) }
    wait_for { File.binread(@rails_log).scan(/Proxied GET .* -> 101 Switching Protocols in/).size == 6 }

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Process.kill("TERM", @puma)
    Process.wait(@puma)
    @puma = nil
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 15, "Puma waited for the connections"
    clients.each { |client| assert_nil client.read(1) }
  end
end
