require "rails/generators"

module Cybertrain
  module Generators
    # bin/rails generate cybertrain:install
    #
    # Creates the cybertrain application in app/ctrain (`cybertrain new
    # ctrain`, run in app/), writes config/initializers/cybertrain.rb and
    # adds an example route.
    class InstallGenerator < ::Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)

      class_option :skip_new, type: :boolean, default: false,
                              desc: "Do not run `cybertrain new` (app/ctrain exists or is made by hand)"
      class_option :new_options, type: :string, default: "",
                                 desc: "Options for `cybertrain new`, such as \"--path ~/src/CyberTrain\""

      def create_application
        root = Cybertrain::Rails.config.root_path
        if options[:skip_new] || root.directory?
          say_status :exist, relative(root), :blue
          return
        end

        parent = root.dirname
        FileUtils.mkdir_p(parent)
        cli = Cybertrain::Rails.config.cli
        command = [cli, "new", root.basename.to_s, *options[:new_options].split]
        say_status :run, "#{command.join(" ")} (in #{relative(parent)})"
        return if system(*command, chdir: parent.to_s)

        raise ::Thor::Error, "`#{command.join(" ")}` failed: is the cybertrain gem installed? " \
                             "(gem install cybertrain; `cybertrain doctor` checks the toolchain)"
      end

      def create_initializer
        template "cybertrain.rb", "config/initializers/cybertrain.rb"
      end

      def add_route
        route <<~RUBY.chomp
          # Requests under /ctrain are answered by the cybertrain application in app/ctrain.
          # cybertrain "/ctrain"
        RUBY
      end

      def show_next_steps
        say <<~TEXT

          Next:
            1. Uncomment the cybertrain route in config/routes.rb (or write your own),
               and give the cybertrain application a route with the same path
               (app/ctrain/config/routes.rb).
            2. bin/rails server: the first request to that path starts
               `cybertrain server #{Cybertrain::Rails.config.port}` in app/ctrain.
            3. For production: bin/rails ctrain:build, then run bin/rails ctrain:server
               beside the Rails server (Procfile, systemd, Kamal accessory...).
        TEXT
      end

      private

      def relative(path)
        path.relative_path_from(::Rails.root).to_s
      rescue ArgumentError
        path.to_s
      end
    end
  end
end
