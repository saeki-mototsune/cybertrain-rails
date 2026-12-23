# The specs test/rspec_inprocess_test.rb runs, as a Rails application's
# spec/rails_helper.rb is before anything moved, but for the last require.
ENV["RAILS_ENV"] ||= "test"
require "rails"
require "active_job/railtie"
require "action_mailer/railtie"
require_relative "../config/application"
Rails.application.config.active_job.queue_adapter = :test
Rails.application.config.action_mailer.delivery_method = :test
Rails.application.initialize!

require "rails-controller-testing" if ENV["CONTROLLER_TESTING"] == "1"
require "rspec/rails"
require "cybertrain/rails/rspec"
require "factory_bot"
require "shoulda/matchers"

Cybertrain::Rails::TestHelper.cleanup = ENV["CLEANUP"].to_sym if ENV["CLEANUP"]

# The database Rails has: with SHARE_DB, the application's tables too, made as
# db:test:prepare makes them.
ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define(version: 1) do
  create_table(:notes, force: true) { |t| t.string :text }
  next unless ENV["SHARE_DB"] == "1"

  create_table(:articles) do |t|
    t.string :title
    t.text :body
    t.string :cover_key, :cover_filename, :cover_content_type, :cover_checksum, null: false, default: ""
    t.integer :cover_byte_size, null: false, default: 0
    t.timestamps
  end
  create_table(:comments) { |t| t.string(:commenter); t.text(:body); t.integer(:article_id); t.timestamps }
  create_table(:users) do |t|
    t.string :email_address, :password_digest
    t.boolean :admin, null: false, default: false
    t.integer :failed_attempts, null: false, default: 0
    t.datetime :locked_until
    t.timestamps
  end
  create_table(:sessions) do |t|
    t.integer :user_id
    t.string :ip_address, :user_agent
    t.boolean :remember, null: false, default: false
    t.datetime :last_active_at
    t.timestamps
  end
  create_table(:products) { |t| t.string(:name, :status); t.integer(:quantity, :article_id); t.timestamps }
  create_table(:labels) { |t| t.string(:text); t.integer(:product_id); t.timestamps }
end

class Note < ActiveRecord::Base; end

FactoryBot.find_definitions if FactoryBot.factories.none?

Shoulda::Matchers.configure do |config|
  config.integrate do |with|
    with.test_framework :rspec
    with.library :rails
  end
end

RSpec.configure do |config|
  config.fixture_paths = [File.expand_path("fixtures", __dir__)]
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.include FactoryBot::Syntax::Methods
  config.include ActiveSupport::Testing::TimeHelpers
  config.order = :defined
end
