# Settings and inflections an application keeps in its initializers.
Rails.application.config.cybertrain.database = :primary if ENV["SHARE_DB"] == "1"
Rails.application.config.cybertrain.spec_keep_rails = ENV.fetch("KEEP", "Authentication").split
Rails.autoloaders.main.inflector.inflect("html_report" => "HTMLReport")
require Rails.root.join("app/models/comment") if ENV["LOAD_EARLY"] == "1"
