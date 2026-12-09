require_relative "test_helper"
require "cybertrain/rails/test_help"

# Cybertrain::Rails::TestHelper.server_unreachable, on the process's own
# configuration and supervisor, as an application's tests use it.
class TestHelpTest < Minitest::Test
  def setup
    Cybertrain::Rails.reset!
    @upstream = CybertrainRailsTest::Upstream.new
    @config = Cybertrain::Rails.config
    @config.port = @upstream.port
    @proxy = Cybertrain::Rails.proxy
  end

  def teardown
    Cybertrain::Rails.reset!
    @upstream.shutdown
  end

  def status
    @proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))[0]
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def test_requests_fail_at_once_inside_the_block_and_are_answered_again_after_it
    assert_equal 200, status
    seen = []
    @config.on_unreachable = lambda do |_env, error|
      seen << error.class
      nil
    end
    inside = Cybertrain::Rails::TestHelper.server_unreachable do
      refute_equal @upstream.port, @config.port
      status
    end
    assert_equal 502, inside
    assert_equal [Cybertrain::Rails::BadGateway], seen
    assert_equal @upstream.port, @config.port
    assert_nil @config.spawn
    assert_equal 200, status
  end

  # After TestHelper.start_server the configuration starts a server and
  # waits ten minutes for it, and the supervisor holds a live one: a
  # request to a dead port would wait all of boot_timeout and end as
  # Unavailable. Inside the block nothing is started or waited for.
  def test_no_wait_for_a_server_the_test_process_started
    @config.root = Dir.tmpdir
    @config.command = [RbConfig.ruby, "-e", "sleep"]
    @config.spawn = true
    @config.boot_timeout = 600
    pid = Cybertrain::Rails.supervisor.start
    started = monotonic
    assert_equal 502, Cybertrain::Rails::TestHelper.server_unreachable { status }
    assert_operator monotonic - started, :<, 5
    assert_equal [true, 600, @upstream.port], [@config.spawn, @config.boot_timeout, @config.port]
    assert_equal pid, Cybertrain::Rails.supervisor.pid
    assert Cybertrain::Rails.supervisor.alive?
    assert_equal 200, status
  end

  def test_the_configuration_comes_back_when_the_block_raises
    assert_raises(RuntimeError) { Cybertrain::Rails::TestHelper.server_unreachable { raise "failed" } }
    assert_equal @upstream.port, @config.port
    assert_equal 200, status
    assert_raises(ArgumentError) { Cybertrain::Rails::TestHelper.server_unreachable }
  end
end
