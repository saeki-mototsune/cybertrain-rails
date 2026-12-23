# The test environment is used exclusively to run your application's
# test suite. You never need to work with it otherwise. Remember that
# your test database is "scratch space" for the test suite and is wiped
# and recreated between test runs. Don't rely on the data there!

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # While tests run files are not watched, reloading is not necessary.
  config.enable_reloading = false

  # Eager loading loads your entire application. When running a single test locally,
  # this is usually not necessary, and can slow down your test suite. However, it's
  # recommended that you enable it in continuous integration systems to ensure eager
  # loading is working properly before deploying your code.
  config.eager_load = ENV["CI"].present?

  # Configure public file server for tests with cache-control for performance.
  config.public_file_server.headers = { "cache-control" => "public, max-age=3600" }

  # Show full error reports.
  config.consider_all_requests_local = true
  config.cache_store = :null_store

  # Render exception templates for rescuable exceptions and raise for other exceptions.
  config.action_dispatch.show_exceptions = :rescuable

  # Disable request forgery protection in test environment.
  config.action_controller.allow_forgery_protection = false

  # Print deprecation notices to the stderr.
  config.active_support.deprecation = :stderr

  # Raises error for missing translations.
  # config.i18n.raise_on_missing_translations = true

  # Annotate rendered view with file names.
  # config.action_view.annotate_rendered_view_with_filenames = true

  # Raise error when a before_action's only/except options reference missing actions.
  config.action_controller.raise_on_missing_callback_actions = true

  # cybertrain: specs run on app/ctrain, loaded into the rspec process. An
  # application shares the database in config/initializers/cybertrain.rb, for
  # every environment.
  config.cybertrain.database = :primary
  config.cybertrain.spec_mode = :inprocess
end

# Without a change to a spec file: which specs go through the cybertrain
# routes, and which only Rails' code can pass. Usually in spec/rails_helper.rb.
if defined?(RSpec.configure) && Rails.application.config.cybertrain.routes_enabled?
  RSpec.configure do |config|
    config.define_derived_metadata(file_path: %r{/spec/(requests|system)/}) { |metadata| metadata[:cybertrain] = true }
    # Rails' own views and routes; the pages are in the request and system specs.
    config.filter_run_excluding type: ->(type) { %i[view routing].include?(type) }
    config.filter_run_excluding full_description: Regexp.union(
      # Session values are Strings.
      "ArticlesController GET #show assigns the article and remembers it",
      # cybertrain's ApplicationController rescues the error and answers 404.
      "ArticlesController GET #show raises for a missing article"
    )
  end
end
