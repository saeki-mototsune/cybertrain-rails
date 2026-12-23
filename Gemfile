source "https://rubygems.org"

gemspec

gem "minitest"
gem "rake"
gem "webrick"
# Sharing Rails' database (test/database_test.rb, test/rails_app_test.rb).
gem "activerecord"
gem "sqlite3"
# The Puma plugin (test/puma_plugin_test.rb).
gem "puma"
# The RSpec entry point (test/rspec_test.rb runs a spec suite with it;
# its system spec needs Capybara, on the rack_test driver).
gem "rspec-rails"
gem "capybara"
# What the cybertrain framework requires of Ruby's bundled gems, as a Rails
# application with Action Mailer has it (test/in_process_test.rb).
gem "net-smtp"
