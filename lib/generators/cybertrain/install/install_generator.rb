require "rails/generators"
require "generators/cybertrain/rails_session/rails_session_generator"

module Cybertrain
  module Generators
    # bin/rails generate cybertrain:install
    #
    # Creates the cybertrain application in app/ctrain (`cybertrain new
    # ctrain`, run in app/), writes config/initializers/cybertrain.rb and
    # adds an example route. When Rails' primary database is SQLite or
    # MySQL, the cybertrain application is made for the same database and
    # the initializer shares it (config.cybertrain.database = :primary);
    # --skip-database leaves cybertrain on a database of its own.
    class InstallGenerator < ::Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)

      class_option :skip_new, type: :boolean, default: false,
                              desc: "Do not run `cybertrain new` (app/ctrain exists or is made by hand)"
      class_option :new_options, type: :string, default: "",
                                 desc: "Options for `cybertrain new`, such as \"--path ~/src/CyberTrain\""
      class_option :skip_database, type: :boolean, default: false,
                                   desc: "Do not share Rails' primary database with cybertrain"

      def create_application
        root = Cybertrain::Rails.config.root_path
        if options[:skip_new] || root.directory?
          say_status :exist, relative(root), :blue
          return
        end

        parent = root.dirname
        FileUtils.mkdir_p(parent)
        cli = Cybertrain::Rails.config.cli
        extra = options[:new_options].split
        extra << "--database=mysql" if shared_database == :mysql && extra.none? { |o| o.start_with?("--database") }
        command = [cli, "new", root.basename.to_s, *extra]
        say_status :run, "#{command.join(" ")} (in #{relative(parent)})"
        return if system(Cybertrain::Rails.outside_bundle, *command, chdir: parent.to_s)

        raise ::Thor::Error, "`#{command.join(" ")}` failed: is the cybertrain gem installed? " \
                             "(gem install cybertrain; `cybertrain doctor` checks the toolchain)"
      end

      # The concern that reads config.cybertrain.forward_session; does
      # nothing until a controller includes it. One already there is kept
      # (`generate cybertrain:rails_session` replaces it).
      def create_rails_session_concern
        root = Cybertrain::Rails.config.root_path
        path = root.join(RailsSessionGenerator::CONCERN)
        return if !root.directory? || path.file?

        copy_file File.join(RailsSessionGenerator.source_root, "rails_session.rb"), path.to_s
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

      # Rails 8's config/puma.rb runs Solid Queue in Puma behind
      # SOLID_QUEUE_IN_PUMA; the cybertrain server gets the same switch.
      def add_puma_plugin
        puma = File.join(destination_root, "config/puma.rb")
        return unless File.file?(puma)
        return if File.read(puma).include?("plugin :cybertrain")

        append_to_file "config/puma.rb", <<~RUBY

          # Run the cybertrain server (app/ctrain's built binary) beside Puma: started after
          # boot, restarted if it exits, stopped with Puma. See cybertrain-rails' README.
          plugin :cybertrain if ENV["CYBERTRAIN_IN_PUMA"]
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
               beside the Rails server (Procfile, systemd, Kamal accessory...), or set
               CYBERTRAIN_IN_PUMA=1 and let Puma run it (config/puma.rb).
            4. Tests: require "cybertrain/rails/test_help" in test/test_helper.rb and
               include Cybertrain::Rails::TestHelper in the integration tests that reach
               cybertrain routes.
        TEXT
        return unless shared_database

        say <<~TEXT
            5. cybertrain shares Rails' primary database. Write migrations in Rails, then
               bin/rails db:migrate (or bin/rails ctrain:schema): app/ctrain/db/schema.rb
               follows, and cybertrain makes its models from it.
        TEXT
      end

      private

      # :sqlite or :mysql when the cybertrain application shares Rails'
      # primary database, nil when it keeps its own.
      def shared_database
        return @shared_database if defined?(@shared_database)

        @shared_database = nil
        return nil if options[:skip_database]

        begin
          hash = Cybertrain::Rails::Database.configuration_for("primary", ::Rails.env)
          @shared_database = Cybertrain::Rails::Database.kind_of(hash[:adapter])
        rescue Cybertrain::Rails::Error => e
          say_status :skip, "sharing the database: #{e.message}", :yellow
        end
        @shared_database
      end

      def relative(path)
        path.relative_path_from(::Rails.root).to_s
      rescue ArgumentError
        path.to_s
      end
    end
  end
end
