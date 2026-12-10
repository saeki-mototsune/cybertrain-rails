require "ipaddr"

module Cybertrain
  module Rails
    # Points the cybertrain application at a database Rails manages, by the
    # environment variables cybertrain reads at boot:
    #
    # - SQLite (Rails' `sqlite3` adapter): CYBERTRAIN_DATABASE, the file's
    #   absolute path (the binary runs in dist/, the development server in
    #   app/ctrain, so a relative path would name another file).
    # - MySQL 8.0 (`mysql2`, `trilogy`): DATABASE_URL, rewritten as the
    #   mysql://USER:PASSWORD@HOST:PORT/NAME?... URL cybertrain's own driver
    #   takes (Rails' mysql2:// or trilogy:// URL, or database.yml's keys).
    #
    # cybertrain has no other adapter: a cybertrain application is built for
    # SQLite or for MySQL (`require "cybertrain/mysql"` in bin/NAME.rb), and
    # PostgreSQL is not one of them. Anything else raises Error.
    module Database
      SQLITE_ADAPTERS = %w[sqlite3].freeze
      MYSQL_ADAPTERS = %w[mysql2 trilogy].freeze

      # The tables cybertrain creates for its own services (jobs, the
      # cache, streams, feeds, leases, the scheduler, the test marker): kept out of
      # Rails' db/schema.rb when the two share a database. cybertrain's
      # dumper leaves them out of its own db/schema.rb in the same way.
      FRAMEWORK_TABLES = /\Acybertrain_/

      # The hosts cybertrain connects to without TLS (ssl_mode=disabled):
      # loopback and private addresses only (cybertrain's configuration
      # guide, "MySQL").
      PRIVATE_NETWORKS = %w[127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 ::1/128 fc00::/7]
                         .map { |net| IPAddr.new(net) }.freeze

      module_function

      # :sqlite, :mysql, or an Error naming what cybertrain supports.
      def kind_of(adapter)
        name = adapter.to_s
        return :sqlite if SQLITE_ADAPTERS.include?(name)
        return :mysql if MYSQL_ADAPTERS.include?(name)

        raise Error, "Rails' database uses the #{name.empty? ? "(unknown)" : name} adapter; " \
                     "cybertrain connects to SQLite (sqlite3) and MySQL 8.0 (mysql2, trilogy) only. " \
                     "Leave config.cybertrain.database unset and give cybertrain a database of its own, " \
                     "or reach this one through Rails (an internal HTTP API)"
      end

      # The configuration hash (Symbol keys) of the database named `name`
      # in database.yml (or DATABASE_URL) for `env_name`, without
      # connecting to it.
      def configuration_for(name, env_name)
        unless defined?(::ActiveRecord::Base)
          raise Error, "config.cybertrain.database needs Active Record (require \"active_record/railtie\")"
        end

        db_config = ::ActiveRecord::Base.configurations.configs_for(env_name: env_name.to_s, name: name.to_s,
                                                                    include_hidden: true)
        unless db_config
          raise Error, "config.cybertrain.database is #{name.to_s.inspect}, and database.yml has no database " \
                       "of that name for #{env_name}"
        end

        db_config.configuration_hash
      end

      # The variables that point cybertrain at the database `hash` (an
      # Active Record configuration hash) describes. `root` resolves a
      # relative SQLite path, as Rails does.
      def env_for(hash, root:)
        hash = hash.to_h.transform_keys(&:to_sym)
        case kind_of(hash[:adapter])
        when :sqlite
          { "CYBERTRAIN_DATABASE" => sqlite_path(hash, root) }
        when :mysql
          { "DATABASE_URL" => mysql_url(hash) }
        end
      end

      def sqlite_path(hash, root)
        database = hash[:database].to_s
        if database.empty? || database == ":memory:" || database.start_with?("file:")
          raise Error, "Rails' SQLite database is #{database.empty? ? "not set" : database.inspect}; " \
                       "cybertrain can share a database file only (a path)"
        end

        File.expand_path(database, root.to_s)
      end

      def mysql_url(hash)
        host = hash[:host].to_s
        if host.empty?
          if hash[:socket] && !hash[:socket].to_s.empty?
            raise Error, "Rails connects to MySQL through the socket #{hash[:socket]}; cybertrain connects " \
                         "over TCP only: give the database a host: (127.0.0.1) in database.yml"
          end
          host = "127.0.0.1"
        end
        database = hash[:database].to_s
        raise Error, "Rails' MySQL configuration names no database" if database.empty?

        user = (hash[:username] || hash[:user]).to_s
        password = hash[:password].to_s
        userinfo = escape(user)
        userinfo += ":#{escape(password)}" unless password.empty?
        port = hash[:port].to_s.empty? ? 3306 : Integer(hash[:port])
        host_part = host.include?(":") ? "[#{host}]" : host

        params = []
        params << "ssl_mode=#{ssl_mode(hash[:ssl_mode], host)}"
        %i[connect_timeout read_timeout write_timeout].each do |key|
          params << "#{key}=#{Integer(hash[key])}" unless hash[key].to_s.empty?
        end

        "mysql://#{userinfo}@#{host_part}:#{port}/#{escape(database)}?#{params.join("&")}"
      end

      # cybertrain's ssl_mode from Rails' (mysql2's DISABLED, PREFERRED,
      # REQUIRED, VERIFY_CA, VERIFY_IDENTITY, any case). cybertrain either
      # verifies the certificate and the host name or uses no TLS, and the
      # latter only to a loopback or private address:
      # - DISABLED: disabled.
      # - REQUIRED, VERIFY_CA, VERIFY_IDENTITY: verify (cybertrain has no
      #   mode that encrypts without checking).
      # - PREFERRED or none (mysql2's default): disabled for a loopback or
      #   private host, where a development server has no certificate;
      #   verify for any other.
      def ssl_mode(rails_mode, host)
        case rails_mode.to_s.downcase
        when "disabled"
          unless private_host?(host)
            raise Error, "Rails' MySQL ssl_mode is DISABLED for #{host}; cybertrain connects without TLS only " \
                         "to localhost or a private address: use VERIFY_IDENTITY"
          end
          "disabled"
        when "required", "verify_ca", "verify_identity"
          "verify"
        else
          private_host?(host) ? "disabled" : "verify"
        end
      end

      def private_host?(host)
        return true if host == "localhost"

        address = IPAddr.new(host)
        PRIVATE_NETWORKS.any? { |net| net.include?(address) }
      rescue IPAddr::Error
        false
      end

      # Percent-encodes everything but RFC 3986's unreserved characters
      # (cybertrain percent-decodes the user, the password and the name).
      def escape(text)
        text.to_s.b.gsub(/[^A-Za-z0-9\-._~]/n) { |c| format("%%%02X", c.ord) }
      end

      # :sqlite or :mysql: the database the cybertrain application in
      # `root` is built for, from the cybertrain entry bin/NAME.rb requires
      # ("cybertrain/mysql" or "cybertrain/core/mysql" for MySQL). nil when
      # bin/NAME.rb is missing.
      def application_kind(root, app_name)
        entry = File.join(root.to_s, "bin", "#{app_name}.rb")
        return nil unless File.file?(entry)

        source = File.read(entry)
        source.match?(%r{^\s*require\s*\(?\s*["']cybertrain/(core/)?mysql["']}) ? :mysql : :sqlite
      end

      # Raises when the cybertrain application is built for another database
      # than the one Rails uses: the binary would ignore the variable.
      def check_application!(kind, root, app_name)
        built = application_kind(root, app_name)
        return if built.nil? || built == kind

        entry = "bin/#{app_name}.rb"
        if kind == :mysql
          raise Error, "Rails' database is MySQL, and #{root} is built for SQLite (#{entry} requires " \
                       "\"cybertrain\"): require \"cybertrain/mysql\" in #{entry} and bin/db.rb " \
                       "(cybertrain's configuration guide, \"MySQL\")"
        else
          raise Error, "Rails' database is SQLite, and #{root} is built for MySQL (#{entry} requires " \
                       "\"cybertrain/mysql\"): require \"cybertrain\" in #{entry} and bin/db.rb"
        end
      end
    end
  end
end
