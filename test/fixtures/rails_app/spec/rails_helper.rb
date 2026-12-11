# The spec suite test/rspec_test.rb runs, as an application's
# spec/rails_helper.rb would set it up. DB_PATH names a scratch SQLite
# database, FAKE_SERVER the stand-in for `cybertrain server`.
ENV["RAILS_ENV"] = "test"
require_relative "../config/application"
# The server runs outside the bundle: give it this bundle's sqlite3.
sqlite3 = Gem.loaded_specs.fetch("sqlite3").full_require_paths.flat_map { |path| ["-I", path] }
Rails.application.config.cybertrain.command = [RbConfig.ruby, *sqlite3, ENV.fetch("FAKE_SERVER")]
# Request specs' www.example.com, as a Rails application's test environment allows it.
Rails.application.config.hosts.clear
Rails.application.initialize!

ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define do
  create_table :articles, force: true do |t|
    t.string :title
  end
  create_table :categories, force: true do |t|
    t.string :name
  end
end

class Article < ActiveRecord::Base; end
class Category < ActiveRecord::Base; end

require "rspec/rails"
require "cybertrain/rails/rspec"

Cybertrain::Rails::TestHelper.keep_tables = %w[categories]
Category.create!(name: "kept") if Category.none?

RSpec.configure do |config|
  config.fixture_paths = [File.expand_path("fixtures", __dir__)]
  config.global_fixtures = :all
  config.use_transactional_fixtures = true
  config.include ActiveSupport::Testing::TimeHelpers
  config.order = :defined
  # Existing spec files, tagged without editing them.
  config.define_derived_metadata(file_path: %r{/spec/(requests/articles|off)}) do |metadata|
    metadata[:cybertrain] = true
  end
end

# What the cybertrain server sees: its JSON answer.
def server_sees(path = "/ctrain/articles")
  get path
  JSON.parse(response.body)
end
