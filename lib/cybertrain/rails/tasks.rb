module Cybertrain
  module Rails
    # What the ctrain:* rake tasks run.
    module Tasks
      module_function

      def config
        Cybertrain::Rails.config
      end

      # Runs the cybertrain CLI with args in the application's directory;
      # aborts the rake run when it fails.
      def cli(*args)
        run([config.cli, *args])
      end

      def server
        require_root
        command = config.server_command
        if !config.local? && !config.command && !File.executable?(command.first)
          abort "#{command.first} is missing: run bin/rails ctrain:build first"
        end
        dir = config.server_dir
        env = begin
          config.server_env
        rescue Error => e
          abort "[cybertrain] #{e.message}"
        end
        puts "[cybertrain] #{command.join(" ")} in #{dir} (port #{config.port})"
        Kernel.exec(Rails.outside_bundle(env), *command, chdir: dir.to_s)
      end

      def migrate
        if config.local? || !File.executable?(config.binary_path.to_s)
          run([config.cli, "db", "migrate"], env: cli_env)
        else
          run([config.binary_path.to_s, "migrate"], env: config.server_env, dir: config.server_dir)
        end
      end

      # `cybertrain db schema` on the shared database: writes
      # app/ctrain/db/schema.rb from the tables Rails' migrations made, so
      # the next build makes cybertrain models of them.
      def schema
        unless config.database?
          abort "[cybertrain] ctrain:schema needs a shared database: set config.cybertrain.database = :primary"
        end

        run([config.cli, "db", "schema"], env: cli_env)
      end

      # After Rails' db:migrate or db:rollback, in development with a shared
      # database: ctrain:schema, warning instead of failing the migration
      # (it has already been applied).
      def schema_after_migrate
        return unless config.database? && config.schema_after_migrate && config.development?
        return unless config.root_path.directory?

        run([config.cli, "db", "schema"], env: database_env, fail: :warn)
      end

      def database_env
        config.database_env
      rescue Error => e
        abort "[cybertrain] #{e.message}"
      end

      def cli_env
        config.cli_env
      rescue Error => e
        abort "[cybertrain] #{e.message}"
      end

      def run(command, env: {}, dir: nil, fail: :abort)
        dir ||= require_root
        puts "[cybertrain] #{command.join(" ")} in #{dir}"
        ok = system(Rails.outside_bundle(env), *command, chdir: dir.to_s)
        return true if ok

        status = ok.nil? ? "could not be started (is #{command.first} installed?)" : "failed"
        message = "[cybertrain] #{command.first} #{status}"
        abort message if fail == :abort
        warn "#{message}; run bin/rails ctrain:schema once it is fixed"
        false
      end

      def require_root
        root = config.root_path
        return root if root.directory?

        abort "#{root} is missing: create it with `bin/rails generate cybertrain:install`"
      end
    end
  end
end
