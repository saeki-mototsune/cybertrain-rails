require "rails/railtie"

module Cybertrain
  module Rails
    class Railtie < ::Rails::Railtie
      config.cybertrain = Cybertrain::Rails.config

      # app/ctrain sits under app/, whose subdirectories Rails autoloads and
      # eager loads; its Ruby is cybertrain's (Spinel's subset, its own
      # constants), never Rails'. Keep Zeitwerk out of it.
      initializer "cybertrain.ignore_application" do
        root = Cybertrain::Rails.config.root_path.to_s
        ::Rails.autoloaders.each { |loader| loader.ignore(root) }
      end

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
      end
    end
  end
end
