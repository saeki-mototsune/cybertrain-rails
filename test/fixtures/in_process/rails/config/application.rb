# The Rails side of test/in_process_test.rb: copied to a scratch directory,
# with a copy of CyberTrain's examples/blog (and ../ctrain over it) as
# app/ctrain. Some of its classes have moved there and are leftovers here.
require "rails"
require "active_record/railtie"
require "action_controller/railtie"
require "cybertrain/rails"

module InProcessApp
  class Application < Rails::Application
    config.root = File.expand_path("..", __dir__)
    config.load_defaults Rails::VERSION::STRING.to_f
    config.secret_key_base = "x" * 64
    config.logger = Logger.new(File::NULL)
    config.time_zone = "Tokyo"
  end
end
