require "rails/generators"

module Cybertrain
  module Generators
    # bin/rails generate cybertrain:rails_session
    #
    # Writes the RailsSession concern into the cybertrain application
    # (app/ctrain/app/controllers/concerns/rails_session.rb), which reads
    # what config.cybertrain.forward_session sends. cybertrain:install
    # writes it too; this is for an application made before it did.
    class RailsSessionGenerator < ::Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)

      CONCERN = "app/controllers/concerns/rails_session.rb"

      def create_concern
        root = Cybertrain::Rails.config.root_path
        unless root.directory?
          raise ::Thor::Error, "#{root} is missing: create it with `bin/rails generate cybertrain:install`"
        end

        copy_file "rails_session.rb", root.join(CONCERN).to_s
      end

      def show_next_steps
        say <<~TEXT

          Next:
            1. Name what cybertrain may read, in config/initializers/cybertrain.rb:
                 config.cybertrain.forward_session = %w[user_id locale]
            2. `include RailsSession` in app/ctrain's ApplicationController;
               rails_session["user_id"] is then the value, "" when there is none.
            3. Restart the cybertrain server: it needs CYBERTRAIN_RAILS_SESSION_KEY,
               which this gem sets for a server it starts.
        TEXT
      end
    end
  end
end
