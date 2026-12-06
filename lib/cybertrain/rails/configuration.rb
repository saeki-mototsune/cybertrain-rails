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
      # then the compiled binary), `dist/NAME server` elsewhere.
      attr_accessor :command
      # The `cybertrain` executable the rake tasks and the default
      # development command run.
      attr_accessor :cli
      # Extra environment variables for a server this gem starts.
      attr_accessor :env
      # Host names the server accepts besides localhost (cybertrain's
      # CYBERTRAIN_ALLOWED_HOSTS). nil: the plain host names in
      # Rails' config.hosts.
      attr_accessor :allowed_hosts
      # Seconds the proxy waits to connect, for a response, and for a server
      # it started to answer.
      attr_accessor :open_timeout, :read_timeout, :boot_timeout
      # Send the browser's Host header upstream (true), or host:port (false).
      # cybertrain builds absolute URLs from it.
      attr_accessor :preserve_host
      # Run ctrain:build before assets:precompile, so a deploy that
      # precompiles assets also builds the binary. Needs Spinel on the
      # machine that builds.
      attr_accessor :build_on_precompile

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
      end

      # The application directory as an absolute Pathname.
      def root_path
        path = Pathname.new(root.to_s)
        return path if path.absolute?

        base = defined?(::Rails.root) && ::Rails.root ? ::Rails.root : Pathname.new(Dir.pwd)
        base.join(path)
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

      def spawn?
        spawn.nil? ? development? : spawn
      end

      # The command a server this gem (or ctrain:server) starts runs, in
      # root_path.
      def server_command
        return Array(command) if command
        return [cli, "server", port.to_s] if development?

        [binary_path.to_s, "server"]
      end

      # The directory server_command runs in: the application in
      # development, dist/ for the built binary (it finds public/, storage/
      # and tmp/ beside it, as `cd dist && ./NAME` does).
      def server_dir
        return root_path if command || development?

        root_path.join("dist")
      end

      # The environment of that command: the port and address, the host
      # names, and trusting this process's X-Forwarded-For.
      def server_env
        result = {
          "PORT" => port.to_s,
          "CYBERTRAIN_HOST" => host.to_s,
          "CYBERTRAIN_TRUSTED_PROXY" => "1"
        }
        hosts = resolved_allowed_hosts
        result["CYBERTRAIN_ALLOWED_HOSTS"] = hosts.join(",") unless hosts.empty?
        result.merge(env.to_h { |k, v| [k.to_s, v.to_s] })
      end

      def resolved_allowed_hosts
        return Array(allowed_hosts).map(&:to_s) if allowed_hosts

        rails_hosts = defined?(::Rails.application) && ::Rails.application ? ::Rails.application.config.hosts : []
        # cybertrain takes exact names only: skip regexps, IP ranges and
        # ".example.com" (subdomain) entries.
        Array(rails_hosts).grep(String).reject { |h| h.start_with?(".") || h.empty? }.uniq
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
