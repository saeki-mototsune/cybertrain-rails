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

      rake_tasks do
        load File.expand_path("tasks.rake", __dir__)
      end

      generators do
        require "generators/cybertrain/install/install_generator"
      end
    end
  end
end
