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
        if !config.development? && !config.command && !File.executable?(command.first)
          abort "#{command.first} is missing: run bin/rails ctrain:build first"
        end
        dir = config.server_dir
        puts "[cybertrain] #{command.join(" ")} in #{dir} (port #{config.port})"
        Kernel.exec(config.server_env, *command, chdir: dir.to_s)
      end

      def migrate
        if config.development? || !File.executable?(config.binary_path.to_s)
          cli("db", "migrate")
        else
          run([config.binary_path.to_s, "migrate"], env: config.server_env, dir: config.server_dir)
        end
      end

      def run(command, env: {}, dir: nil)
        dir ||= require_root
        puts "[cybertrain] #{command.join(" ")} in #{dir}"
        ok = system(env, *command, chdir: dir.to_s)
        return if ok

        status = ok.nil? ? "could not be started (is #{command.first} installed?)" : "failed"
        abort "[cybertrain] #{command.first} #{status}"
      end

      def require_root
        root = config.root_path
        return root if root.directory?

        abort "#{root} is missing: create it with `bin/rails generate cybertrain:install`"
      end
    end
  end
end
