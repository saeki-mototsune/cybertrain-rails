require "rails"

module Cybertrain
  module Rails
    class Railtie < ::Rails::Railtie
      config.cybertrain = Cybertrain::Rails.config

      # The proxy raises these when the server cannot be reached: Rails
      # renders them with the right status, as it does a controller's
      # ActiveRecord::RecordNotFound.
      config.action_dispatch.rescue_responses.merge!(
        "Cybertrain::Rails::BadGateway" => :bad_gateway,
        "Cybertrain::Rails::Unavailable" => :service_unavailable,
        "Cybertrain::Rails::Error" => :service_unavailable
      )

      # app/ctrain sits under app/, whose subdirectories Rails autoloads and
      # eager loads; its Ruby is cybertrain's (Spinel's subset, its own
      # constants), never Rails'. Keep Zeitwerk out of it.
      initializer "cybertrain.ignore_application" do
        root = Cybertrain::Rails.config.root_path.to_s
        ::Rails.autoloaders.each { |loader| loader.ignore(root) }
      end

      # config.spec_mode :inprocess: Rails' files of the classes that moved
      # to the cybertrain application are kept from Zeitwerk, which must hear
      # of it before it is set up; after the application's initializers,
      # which may hold its inflections and config.cybertrain's settings.
      #
      # Among Rails' last initializers, where that set-up is. As one of this
      # railtie's, `after: :load_config_initializers` would run the
      # application's config/initializers before the gems listed after this
      # one, in every environment. As one of the application's, Rails would
      # put the application's own after it, and it before config/initializers
      # with one that has to be.
      ::Rails::Application::Finisher.initializer("cybertrain.ignore_leftovers", before: :setup_main_autoloader) do
        InProcess.ignore_leftovers!(::Rails.autoloaders) if InProcess.enabled?
      end

      # Then the application is loaded before Rails eager loads, or anything
      # refers to one of its classes. The first of the application's
      # to_prepare blocks, since a railtie's are added first; once, whatever
      # Rails reloads.
      config.to_prepare { InProcess.load! if InProcess.enabled? }

      # With a shared database, cybertrain's own tables (cybertrain_jobs,
      # cybertrain_cache...) live in Rails' database too: keep them out of
      # Rails' db/schema.rb, as cybertrain keeps them out of its own.
      # After the application's initializers, where config.cybertrain.database
      # is usually set.
      config.after_initialize do
        if Cybertrain::Rails.config.database? && defined?(::ActiveRecord::SchemaDumper)
          ignored = ::ActiveRecord::SchemaDumper.ignore_tables
          pattern = Cybertrain::Rails::Database::FRAMEWORK_TABLES
          ::ActiveRecord::SchemaDumper.ignore_tables = ignored + [pattern] unless ignored.include?(pattern)
        end
      end

      rake_tasks do
        load File.expand_path("tasks.rake", __dir__)
      end

      generators do
        require "generators/cybertrain/install/install_generator"
        require "generators/cybertrain/rails_session/rails_session_generator"
        require "generators/cybertrain/scaffold/scaffold_generator"
      end
    end
  end
end
