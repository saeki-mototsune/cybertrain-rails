require_relative "test_helper"
require "tmpdir"
require "open3"

# Boots a real Puma with `plugin :cybertrain` and a stand-in server.
class PumaPluginTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @server_port = CybertrainRailsTest.free_port
    @puma_port = CybertrainRailsTest.free_port
    File.write(File.join(@dir, "server.rb"), <<~RUBY)
      require "socket"
      File.open("starts", "a") { |f| f.puts Process.pid }
      listener = TCPServer.new("127.0.0.1", Integer(ARGV[0]))
      loop { listener.accept.close }
    RUBY
    File.write(File.join(@dir, "config.ru"), "run ->(_env) { [200, {}, [\"ok\"]] }\n")
    File.write(File.join(@dir, "puma.rb"), <<~RUBY)
      bind "tcp://127.0.0.1:#{@puma_port}"
      plugin :cybertrain
      cybertrain_command [#{RbConfig.ruby.inspect}, "server.rb", "#{@server_port}"]
    RUBY
  end

  def teardown
    if @puma
      begin
        Process.kill("KILL", @puma)
        Process.wait(@puma)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end
    starts.each do |pid|
      Process.kill("KILL", Integer(pid))
    rescue Errno::ESRCH
      nil
    end
    FileUtils.rm_rf(@dir)
  end

  def starts
    path = File.join(@dir, "starts")
    File.exist?(path) ? File.readlines(path, chomp: true) : []
  end

  def listening?(port)
    Socket.tcp("127.0.0.1", port, connect_timeout: 0.2).close
    true
  rescue SystemCallError
    false
  end

  def wait_for(timeout = 20)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      flunk "timed out: #{File.read(@log) if @log && File.exist?(@log)}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.1
    end
  end

  def test_runs_restarts_and_stops_the_server_with_puma
    @log = File.join(@dir, "puma.log")
    puma = Gem.bin_path("puma", "puma")
    @puma = Process.spawn({ "RUBYOPT" => "-I#{LIB}" }, RbConfig.ruby, puma, "-C", "puma.rb", "config.ru",
                          chdir: @dir, out: @log, err: %i[child out])
    wait_for { listening?(@server_port) && listening?(@puma_port) }
    assert_equal 1, starts.size

    Process.kill("KILL", Integer(starts.first))
    wait_for { starts.size == 2 && listening?(@server_port) }

    Process.kill("TERM", @puma)
    Process.wait(@puma)
    @puma = nil
    wait_for(5) { !listening?(@server_port) }
    log = File.read(@log)
    assert_match(/\[cybertrain\] starting .*server\.rb/, log)
    assert_match(/exited \(signal 9\); starting it again in 1s/, log)
    assert_match(/\[cybertrain\] stopping the cybertrain server/, log)
  end
end
