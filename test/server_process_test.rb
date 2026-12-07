require_relative "test_helper"
require "tmpdir"
require "cybertrain/rails/server_process"

class ServerProcessTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    @messages = Queue.new
    # Records each start, then sleeps until killed.
    @command = [RbConfig.ruby, "-e", 'File.open("starts", "a") { |f| f.puts Process.pid }; sleep']
    @process = Cybertrain::Rails::ServerProcess.new(@command, dir: @dir, log: ->(m) { @messages << m })
  end

  def teardown
    @process.stop
    FileUtils.rm_rf(@dir)
  end

  def starts
    path = File.join(@dir, "starts")
    File.exist?(path) ? File.readlines(path, chomp: true) : []
  end

  def wait_for(timeout = 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      flunk "timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.05
    end
  end

  def test_starts_again_after_an_exit_with_a_growing_backoff
    @process.start
    wait_for { starts.size == 1 }
    Process.kill("KILL", @process.pid)
    wait_for { @process.tick; starts.size == 2 }
    Process.kill("KILL", @process.pid)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    wait_for { @process.tick; starts.size == 3 }
    # The second restart waits 2s, the first 1s.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 1.9
    messages = []
    messages << @messages.pop until @messages.empty?
    assert(messages.any? { |m| m.include?("exited (signal 9); starting it again in 1s") }, messages.inspect)
    assert(messages.any? { |m| m.include?("starting it again in 2s") }, messages.inspect)
  end

  def test_stop_ends_the_server_and_keeps_it_stopped
    @process.start
    wait_for { starts.size == 1 }
    pid = @process.pid
    @process.stop
    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
    @process.tick
    sleep 0.2
    assert_equal 1, starts.size
    refute @process.alive?
  end

  def test_tick_does_nothing_before_start
    @process.tick
    assert_nil @process.pid
  end
end
