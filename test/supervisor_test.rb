require_relative "test_helper"
require "tmpdir"

class SupervisorTest < Minitest::Test
  # A stand-in server: listens on PORT, answers every request with the
  # environment it was started with, and records its pid.
  FAKE_SERVER = <<~RUBY.freeze
    require "socket"
    File.write("pid", Process.pid.to_s)
    sleep Float(ENV.fetch("DELAY", "0"))
    server = TCPServer.new(ENV.fetch("CYBERTRAIN_HOST"), Integer(ENV.fetch("PORT")))
    loop do
      client = server.accept
      while (line = client.gets) && line != "\\r\\n"; end
      body = [ENV["PORT"], ENV["CYBERTRAIN_TRUSTED_PROXY"], ENV["EXTRA"], Dir.pwd].join(",")
      client.write("HTTP/1.1 200 OK\\r\\ncontent-length: \#{body.bytesize}\\r\\nconnection: close\\r\\n\\r\\n\#{body}")
      client.close
    end
  RUBY

  def setup
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "fake_server.rb"), FAKE_SERVER)
    @config = CybertrainRailsTest.config_for(CybertrainRailsTest.free_port)
    @config.root = @dir
    @config.spawn = true
    @config.boot_timeout = 10
    @config.command = [RbConfig.ruby, "fake_server.rb"]
    @config.env = { "EXTRA" => "x" }
    @supervisor = Cybertrain::Rails::Supervisor.new(@config, logger: Logger.new(File::NULL))
  end

  def teardown
    @supervisor.stop
    FileUtils.rm_rf(@dir)
  end

  def test_starts_the_server_on_the_first_request_and_stops_it
    proxy = Cybertrain::Rails::Proxy.new(config: @config, supervisor: @supervisor)
    refute @supervisor.reachable?
    response = proxy.call(Rack::MockRequest.env_for("http://rails.example/x"))
    assert_equal 200, response[0]
    assert_equal "#{@config.port},1,x,#{File.realpath(@dir)}", CybertrainRailsTest.body_of(response)

    pid = @supervisor.pid
    assert_equal pid.to_s, File.read(File.join(@dir, "pid"))
    # A second request reuses it.
    proxy.call(Rack::MockRequest.env_for("http://rails.example/y"))
    assert_equal pid, @supervisor.pid

    @supervisor.stop
    refute @supervisor.reachable?
    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
  end

  def test_waits_for_a_slow_server
    @config.env = { "DELAY" => "0.5" }
    @supervisor.ensure_running
    assert @supervisor.reachable?
  end

  def test_gives_up_after_boot_timeout
    @config.env = { "DELAY" => "5" }
    @config.boot_timeout = 0.3
    assert_raises(Cybertrain::Rails::Unavailable) { @supervisor.ensure_running }
  end

  # A server that exits before it answers (a build that failed): reported
  # at once when the caller says no one else can be starting it, waited
  # out otherwise (a Puma worker that lost the race to start it).
  def test_a_server_that_exited_is_a_failure_only_when_asked
    @config.command = [RbConfig.ruby, "-e", "exit 1"]
    @config.boot_timeout = 30
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Cybertrain::Rails::Unavailable) { @supervisor.ensure_running(exit_is_failure: true) }
    assert_includes error.message, "exited before it answered"
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10

    @config.boot_timeout = 0.5
    error = assert_raises(Cybertrain::Rails::Unavailable) { @supervisor.ensure_running }
    assert_includes error.message, "within 0.5s"
  end

  def test_does_nothing_when_spawning_is_off
    @config.spawn = false
    @supervisor.ensure_running
    assert_nil @supervisor.pid
  end

  def test_uses_a_server_already_running
    other = Cybertrain::Rails::Supervisor.new(@config, logger: Logger.new(File::NULL))
    other.ensure_running
    @supervisor.ensure_running
    assert_nil @supervisor.pid
  ensure
    other&.stop
  end

  def test_default_commands
    config = Cybertrain::Rails::Configuration.new
    config.root = @dir
    File.write(File.join(@dir, "spin.toml"), "[package]\nname = \"ctrain\"\nversion = \"0.1.0\"\n")
    config.define_singleton_method(:rails_env) { "development" }
    assert_equal ["cybertrain", "server", config.port.to_s], config.server_command
    assert config.spawn?
    assert_equal @dir, config.server_dir.to_s
    config.define_singleton_method(:rails_env) { "production" }
    assert_equal [File.join(@dir, "dist", "ctrain"), "server"], config.server_command
    assert_equal File.join(@dir, "dist"), config.server_dir.to_s
    refute config.spawn?
  end

  # A value that responds to call is called when the environment is built;
  # nil, given or returned, sets no variable (not an empty one).
  def test_env_values_are_called_and_nil_sets_nothing
    @config.env = { "EXTRA" => -> { "late" }, :SYMBOL => 1, "ABSENT" => -> {}, "NIL" => nil, "PORT" => nil, "EMPTY" => "" }
    env = @config.server_env
    assert_equal ["late", "1", ""], env.values_at("EXTRA", "SYMBOL", "EMPTY")
    refute env.key?("ABSENT")
    refute env.key?("NIL")
    assert_equal @config.port.to_s, env["PORT"]
  end

  def test_allowed_hosts_come_from_rails_hosts_by_default
    @config.allowed_hosts = %w[app.test]
    assert_equal "app.test", @config.server_env["CYBERTRAIN_ALLOWED_HOSTS"]
  end
end
