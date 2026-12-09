require "rails/generators"

module Cybertrain
  module Generators
    # bin/rails generate cybertrain:scaffold article title:string body:text
    #
    # Runs `cybertrain generate scaffold` in the cybertrain application
    # (app/ctrain), then routes the resources it added there to it from
    # Rails' config/routes.rb (`cybertrain "/articles"`), so the new pages
    # answer under bin/rails server at once. The arguments and options are
    # cybertrain's (`cybertrain help` lists the field types).
    #
    # With a shared database the migration it writes is cybertrain's
    # (app/ctrain/db/migrate): run it with bin/rails ctrain:migrate, then
    # bin/rails db:schema:dump so Rails' db/schema.rb has the table too.
    class ScaffoldGenerator < ::Rails::Generators::Base
      argument :name, type: :string, banner: "NAME"
      argument :fields, type: :array, default: [], banner: "field:type field:type ... [--any]"

      class_option :skip_route, type: :boolean, default: false,
                                desc: "Do not add a cybertrain route to config/routes.rb"
      class_option :any, type: :boolean, default: false,
                         desc: "Passed to cybertrain: an attachment field accepts any file"

      def generate_in_cybertrain
        root = Cybertrain::Rails.config.root_path
        unless root.directory?
          raise ::Thor::Error, "#{relative(root)} is missing: run bin/rails generate cybertrain:install first"
        end

        command = [Cybertrain::Rails.config.cli, "generate", "scaffold", name, *fields]
        command << "--any" if options[:any]
        say_status :run, "#{command.join(" ")} (in #{relative(root)})"
        @output = +""
        begin
          IO.popen([Cybertrain::Rails.outside_bundle, *command], chdir: root.to_s, err: %i[child out]) do |io|
            io.each_line do |line|
              $stdout.print(line)
              @output << line
            end
          end
        rescue SystemCallError => e
          raise ::Thor::Error, "`#{command.join(" ")}` could not be started: #{e.message}"
        end
        return if $?.success?

        raise ::Thor::Error, "`#{command.join(" ")}` failed"
      end

      def add_route
        return if options[:skip_route]

        paths = added_resources.map { |resource| "/#{resource}" }
        if paths.empty?
          say_status :skip, "cybertrain reported no resources route; add the cybertrain route by hand",
                     :yellow
          return
        end

        routes = File.read(File.join(destination_root, "config/routes.rb"))
        paths.each do |path|
          if routes.match?(/^\s*cybertrain\s*\(?\s*["']#{Regexp.escape(path)}["']/)
            say_status :identical, "cybertrain #{path.inspect}", :blue
          else
            route %(cybertrain "#{path}")
          end
        end
      end

      def show_next_steps
        lines = ["", "Next:"]
        if Cybertrain::Rails.config.database?
          lines << "  bin/rails ctrain:migrate     # cybertrain's migration, on the database shared with Rails"
          lines << "  bin/rails db:schema:dump     # so Rails' db/schema.rb has the table too"
        else
          lines << "  bin/rails ctrain:migrate"
        end
        say lines.join("\n")
      end

      private

      # The plural names of the `resources :name` routes cybertrain's
      # scaffold reports ("route resources :articles", or "identical route
      # ..." when its routes already had it).
      def added_resources
        @output.to_s.scan(/^\s*(?:identical\s+)?route\s+resources\s+:(\w+)/).flatten.uniq
      end

      def relative(path)
        path.relative_path_from(::Rails.root).to_s
      rescue ArgumentError
        path.to_s
      end
    end
  end
end
