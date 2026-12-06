require "rails"
require "action_controller/railtie"
require "active_record/railtie"
require "cybertrain/rails"

module RailsApp
  class Application < Rails::Application
    config.root = File.expand_path("..", __dir__)
    config.load_defaults Rails::VERSION::STRING.to_f
    config.eager_load = true
    config.logger = Logger.new(File::NULL)
    config.secret_key_base = "x" * 64
    config.hosts << "rails.example"
    config.cybertrain.spawn = false
    config.cybertrain.cli = ENV.fetch("FAKE_CLI")
    config.cybertrain.database = ENV["SHARE_DB"] if ENV["SHARE_DB"]
  end
end
