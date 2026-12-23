require "pathname"

module Cybertrain
  module Rails
    # Settings, read from `config.cybertrain` in config/application.rb or an
    # initializer:
    #
    #   config.cybertrain.root = "app/ctrain"   # the cybertrain application
    #   config.cybertrain.port = 3100           # where its server listens
    #   config.cybertrain.spawn = true          # start it on the first request
    class Configuration
      # The cybertrain application's directory, relative to Rails.root
      # unless absolute. `cybertrain new ctrain` run in app/ makes it.
      attr_accessor :root
      # Where the cybertrain server listens. The proxy connects here, and a
      # server this gem starts is told to listen here.
      attr_accessor :host, :port
      # Whether the proxy starts the server when nothing answers on
      # host:port (development by default). In production run it as a
      # process of its own: `bin/rails ctrain:server`.
      attr_accessor :spawn
      # The command that starts the server, as an Array, or nil for the
      # default: `cybertrain server PORT` in development (the CRuby preview,
      # then the compiled binary) and test, `dist/NAME server` elsewhere.
      attr_accessor :command
      # The `cybertrain` executable the rake tasks and the default
      # development command run.
      attr_accessor :cli
      # Extra environment variables for a server this gem starts. A value
      # that responds to call is called when the server's environment is
      # built (ctrain:server, or the first request that starts a server),
      # not when the initializer runs: for a value that needs the booted
      # application, such as a secret derived from Rails' own. nil (given
      # or returned) sets no variable.
      attr_accessor :env
      # Host names the server accepts besides localhost (cybertrain's
      # CYBERTRAIN_ALLOWED_HOSTS). nil: the plain host names in
      # Rails' config.hosts.
      attr_accessor :allowed_hosts
      # Seconds the proxy waits to connect, for a response (its headers,
      # then each read of its body), and for a server it started to answer.
      # A request is sent once: one that times out is not sent again, so
      # open_timeout + read_timeout bounds the wait for the headers.
      attr_accessor :open_timeout, :read_timeout, :boot_timeout
      # Send the browser's Host header upstream (true), or host:port (false).
      # cybertrain builds absolute URLs from it.
      attr_accessor :preserve_host
      # Run ctrain:build before assets:precompile, so a deploy that
      # precompiles assets also builds the binary. Needs Spinel on the
      # machine that builds.
      attr_accessor :build_on_precompile
      # The database Rails manages that the cybertrain application uses too:
      # the name of one of database.yml's databases (:primary, :animals),
      # true for :primary, or nil (the default) to leave cybertrain on its
      # own database. A server this gem starts, ctrain:server,
      # ctrain:migrate and ctrain:schema get CYBERTRAIN_DATABASE (SQLite)
      # or DATABASE_URL (MySQL) for it. See Database.
      attr_accessor :database
      # With a shared database, run ctrain:schema after Rails' db:migrate
      # and db:rollback in development, so app/ctrain/db/schema.rb (which
      # cybertrain makes its models from) follows Rails' migrations.
      attr_accessor :schema_after_migrate
      # Request headers Rails computes for each forwarded request:
      # {"X-User-Id" => ->(request) { ... }}. Each callable gets the
      # ActionDispatch::Request and returns the value, or nil to send no
      # such header. A header of one of these names that the browser sent is
      # always dropped, so the cybertrain application can trust what it
      # reads (request.header("x-user-id")) as long as only this proxy
      # reaches its port.
      attr_accessor :forward_headers
      # What cybertrain may read of Rails' session, sent signed with each
      # forwarded request: the session keys by name, and values Rails
      # computes as {name => ->(request) { ... }}:
      #
      #   config.cybertrain.forward_session = ["locale", { "user_id" => ->(request) { request.env["warden"]&.user&.id } }]
      #
      # Strings, symbols, numbers, true and false are sent (as text), nil is
      # left out, anything else is an Error. Read with the RailsSession
      # concern in the cybertrain application; see ForwardedSession.
      attr_accessor :forward_session
      # What answers a request the cybertrain server did not take (nothing
      # listens on its port, it closed the connection or timed out before
      # the response's headers, or a server this gem started did not come
      # up): a callable given the Rack env and the error (BadGateway,
      # Unavailable or another Cybertrain::Rails::Error), returning a Rack
      # response. nil (the default), or a callable that returns nil, leaves
      # it to Rails: the proxy raises the error. A response whose headers
      # carry "x-cascade" => "pass" makes Rails' router try the routes drawn
      # after the cybertrain one, so a Rails controller kept for the same
      # path answers while the server is down. Only for requests that are
      # safe to answer twice: after a timeout the server may have processed
      # the one it was sent.
      attr_accessor :on_unreachable
      # Whether the `cybertrain` routes answer. Off (CYBERTRAIN_ROUTES=off,
      # 0 or false), each of them passes the request on (X-Cascade: pass)
      # before anything else, so a Rails route drawn after it answers: the
      # controller the cybertrain application replaced, kept for comparison.
      # Cybertrain::Rails::TestHelper then starts no server, and the RSpec
      # tag `cybertrain: true` changes nothing (transactions stay on).
      attr_accessor :routes_enabled
      # Set by Cybertrain::Rails::TestHelper.start_server, which starts the
      # server with CYBERTRAIN_TEST_CLOCK=1: while Time.now is moved
      # (travel_to, freeze_time), the proxy sends it upstream as
      # X-Cybertrain-Test-Time, and the request runs at that time there.
      attr_accessor :test_clock
      # The headers a Rails controller's response gets on top of its own
      # (config.action_dispatch.default_headers: X-Frame-Options,
      # Referrer-Policy...), added to each proxied response for every name
      # the cybertrain server did not send itself (names compared without
      # case), so the response looks like one a controller rendered.
      # true (the default): the Rails application's, read on each request;
      # a Hash: these instead; false or nil: none.
      attr_accessor :default_headers
      # The largest body, in bytes, a route drawn with `etag: true` reads
      # whole so Rack::ETag can digest it (`etag: 10_000` on the route sets
      # its own limit). A larger one is streamed, without an ETag.
      attr_accessor :etag_max_bytes
      # The most WebSocket connections this process relays at once; past
      # it a handshake is answered 503. 0: none. Each takes two of the
      # process's file descriptors (`ulimit -n`, often 1024) and no thread.
      attr_accessor :websocket_max_connections
      # With spec_mode :inprocess, the classes of the cybertrain application
      # whose name stays Rails' in the test process, besides the ones that
      # always do (ApplicationController, ApplicationRecord, I18n...):
      # %w[Current]. cybertrain's are called CybertrainCurrent there.
      attr_accessor :spec_keep_rails
      # With spec_mode :inprocess, the directories of the cybertrain
      # framework and its spinel-* packages (an Array, or a String as in
      # PATH). nil: CYBERTRAIN_LOAD_PATH, else what `cybertrain spin flags`
      # names in the application.
      attr_accessor :spec_load_path

      SPEC_MODES = %i[server inprocess].freeze

      # Held while one of several test processes brings the application up to
      # date, in its tmp/.
      START_LOCK = "tmp/cybertrain-rails-test.lock".freeze

      def initialize
        @root = "app/ctrain"
        @host = "127.0.0.1"
        @port = Integer(ENV.fetch("CTRAIN_PORT", "3100"))
        @spawn = nil
        @command = nil
        @cli = ENV.fetch("CTRAIN_CLI", "cybertrain")
        @env = {}
        @allowed_hosts = nil
        @open_timeout = 5
        @read_timeout = 60
        @boot_timeout = 120
        @preserve_host = true
        @build_on_precompile = false
        @database = nil
        @schema_after_migrate = true
        @forward_headers = {}
        @forward_session = []
        @on_unreachable = nil
        @routes_enabled = Configuration.flag(ENV.fetch("CYBERTRAIN_ROUTES", nil), default: true)
        @test_clock = false
        @default_headers = true
        @etag_max_bytes = 1024 * 1024
        @websocket_max_connections = 400
        @spec_mode = :server
        @spec_keep_rails = []
        @spec_load_path = nil
      end

      # What answers the cybertrain routes in Rails' test environment:
      # :server (the default), the compiled test server; :inprocess, the
      # application itself, loaded into the test process beside Rails (see
      # InProcess). CYBERTRAIN_SPEC=server or inprocess wins over the
      # setting.
      def spec_mode
        given = ENV["CYBERTRAIN_SPEC"].to_s.strip
        return @spec_mode if given.empty?

        mode = given.downcase.to_sym
        return mode if SPEC_MODES.include?(mode)

        raise Error, "CYBERTRAIN_SPEC takes server or inprocess, not #{given.inspect}"
      end

      def spec_mode=(value)
        mode = value.to_s.to_sym
        unless SPEC_MODES.include?(mode)
          raise Error, "config.cybertrain.spec_mode takes :server or :inprocess, not #{value.inspect}"
        end

        @spec_mode = mode
      end

      # A setting read from the environment: off, 0, false and no turn it
      # off, on, 1, true and yes on, anything else (or nothing) is default.
      def self.flag(value, default:)
        case value.to_s.strip.downcase
        when "off", "0", "false", "no" then false
        when "on", "1", "true", "yes" then true
        else default
        end
      end

      def routes_enabled?
        routes_enabled ? true : false
      end

      # default_headers as {lowercase name => value}: the Rails
      # application's (config.action_dispatch.default_headers) for true, {}
      # outside a Rails application or with the setting off. A nil value
      # adds no header.
      def resolved_default_headers
        source = case default_headers
                 when true then rails_default_headers
                 when Hash then default_headers
                 end
        return {} unless source.respond_to?(:each_pair)

        source.each_pair.with_object({}) do |(name, value), result|
          result[name.to_s.downcase] = value.to_s unless value.nil?
        end
      end

      # The application directory as an absolute Pathname.
      def root_path
        path = Pathname.new(root.to_s)
        return path if path.absolute?

        rails_root.join(path)
      end

      # The [package] name in the application's spin.toml: the binary's
      # name under dist/.
      def app_name
        toml = root_path.join("spin.toml")
        raise Error, "#{toml} is missing: is #{root} a cybertrain application?" unless toml.file?

        in_package = false
        toml.each_line do |line|
          stripped = line.strip
          if stripped.start_with?("[")
            in_package = stripped == "[package]"
          elsif in_package && (m = stripped.match(/\Aname\s*=\s*"([^"]+)"/))
            return m[1]
          end
        end
        raise Error, "#{toml} has no [package] name"
      end

      def binary_path
        root_path.join("dist", app_name)
      end

      def development?
        rails_env == "development"
      end

      def test?
        rails_env == "test"
      end

      # Development and test run the application from source
      # (`cybertrain server`, `cybertrain db migrate`); other environments
      # run the built binary.
      def local?
        development? || test?
      end

      def spawn?
        spawn.nil? ? development? : spawn
      end

      # The command a server this gem (or ctrain:server) starts runs, in
      # root_path.
      def server_command
        return Array(command) if command
        return [cli, "server", port.to_s] if local?

        [binary_path.to_s, "server"]
      end

      # The directory server_command runs in: the application in
      # development, dist/ for the built binary (it finds public/, storage/
      # and tmp/ beside it, as `cd dist && ./NAME` does).
      def server_dir
        return root_path if command || local?

        root_path.join("dist")
      end

      # The environment of that command: the port and address, the host
      # names, trusting this process's X-Forwarded-For, and the key of the
      # forwarded session.
      def server_env
        result = {
          "PORT" => port.to_s,
          "CYBERTRAIN_HOST" => host.to_s,
          "CYBERTRAIN_TRUSTED_PROXY" => "1"
        }
        hosts = resolved_allowed_hosts
        result["CYBERTRAIN_ALLOWED_HOSTS"] = hosts.join(",") unless hosts.empty?
        result = result.merge(cli_env).merge(extra_env)
        result[ForwardedSession::KEY_VARIABLE] = forward_session_key if forward_session?
        result
      end

      def forward_session?
        forward_session.respond_to?(:empty?) ? !forward_session.empty? : !forward_session.nil?
      end

      # The key the forwarded session is signed with (64 hex digits),
      # derived from Rails' secret_key_base for this use alone: the secret
      # itself never leaves Rails. A server this gem starts gets it as
      # CYBERTRAIN_RAILS_SESSION_KEY.
      def forward_session_key
        unless defined?(::Rails.application) && ::Rails.application
          raise Error, "config.cybertrain.forward_session needs a Rails application (its secret_key_base)"
        end

        ::Rails.application.key_generator.generate_key("cybertrain-rails forwarded session", 32).unpack1("H*")
      end

      # config.env with its callables called. A nil value, or a callable
      # that returns nil, sets nothing: the variable is left as the server
      # would have it without the entry.
      def extra_env
        env.each_with_object({}) do |(name, value), result|
          value = value.call if value.respond_to?(:call)
          result[name.to_s] = value.to_s unless value.nil?
        end
      end

      # The environment of the cybertrain CLI (and the server): the shared
      # database, and CYBERTRAIN_ENV=test in Rails' test environment, so
      # cybertrain uses its test database and settings there too.
      def cli_env
        result = database_env
        result = result.merge("CYBERTRAIN_ENV" => "test") if test?
        result
      end

      # The name of the shared database in database.yml, or nil.
      def database_name
        case database
        when nil, false then nil
        when true then "primary"
        else database.to_s
        end
      end

      def database?
        !database_name.nil?
      end

      # CYBERTRAIN_DATABASE or DATABASE_URL for the shared database, {}
      # without one. Raises Error when cybertrain cannot use it (another
      # adapter, or an application built for the other database).
      def database_env
        return {} unless database?

        hash = Database.configuration_for(database_name, rails_env)
        kind = Database.kind_of(hash[:adapter])
        Database.check_application!(kind, root_path, app_name) if root_path.join("spin.toml").file?
        Database.env_for(hash, root: rails_root)
      end

      # database_env for the database this process is connected to: Rails'
      # parallel test workers each have one of their own
      # (storage/test.sqlite3-0, -1...), which database.yml does not name.
      # {} when that is not the shared database, or nothing is connected.
      def connected_database_env
        return {} unless database? && defined?(::ActiveRecord::Base) && ::ActiveRecord::Base.connected?

        db_config = ::ActiveRecord::Base.connection_db_config
        return {} unless db_config.name.to_s == database_name

        Database.env_for(db_config.configuration_hash, root: rails_root)
      end

      # Runs the block with the application's start lock held, so that
      # parallel test processes (Rails' parallelize, parallel_tests) bring it
      # up to date one after another. An application directory that is
      # missing is left to the block to report.
      def one_start_at_a_time
        return yield unless root_path.directory?

        path = root_path.join(START_LOCK)
        path.dirname.mkpath
        File.open(path, File::RDWR | File::CREAT) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end

      def rails_root
        defined?(::Rails.root) && ::Rails.root ? ::Rails.root : Pathname.new(Dir.pwd)
      end

      def resolved_allowed_hosts
        return Array(allowed_hosts).map(&:to_s) if allowed_hosts

        rails_hosts = defined?(::Rails.application) && ::Rails.application ? ::Rails.application.config.hosts : []
        # cybertrain takes exact names only: skip regexps, IP ranges and
        # ".example.com" (subdomain) entries.
        Array(rails_hosts).grep(String).reject { |h| h.start_with?(".") || h.empty? }.uniq
      end

      def rails_default_headers
        return nil unless defined?(::Rails.application) && ::Rails.application

        config = ::Rails.application.config
        config.respond_to?(:action_dispatch) ? config.action_dispatch.default_headers : nil
      rescue NoMethodError
        nil
      end

      def rails_env
        if defined?(::Rails.env) && ::Rails.respond_to?(:env)
          ::Rails.env.to_s
        else
          ENV["RAILS_ENV"] || ENV["RACK_ENV"] || "development"
        end
      end
    end
  end
end
