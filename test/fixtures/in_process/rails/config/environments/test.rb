Rails.application.configure do
  config.eager_load = ENV["EAGER"] == "1"
  config.enable_reloading = ENV["RELOAD"] == "1"
  config.consider_all_requests_local = true
  config.action_dispatch.show_exceptions = ENV.fetch("SHOW_EXCEPTIONS", "rescuable").to_sym
  config.hosts.clear

  config.cybertrain.spec_mode = :inprocess unless ENV["SERVER_MODE"] == "1"
  config.cybertrain.cli = ENV["FAKE_CLI"] if ENV["FAKE_CLI"]
  config.cybertrain.env = { "PROBE" => "from config.env", "BLOG_BASE_URL" => -> { "https://blog.test" } }
  config.cybertrain.forward_headers = { "X-User-Id" => ->(request) { request.params["uid"] } }
  config.cybertrain.forward_session = [{ "user_id" => ->(_request) { 7 } }]
end
