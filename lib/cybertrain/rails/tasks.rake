# Rake tasks of cybertrain-rails. Each runs in the cybertrain application's
# directory (config.cybertrain.root, app/ctrain by default).
require "cybertrain/rails/tasks"

namespace :ctrain do
  desc "Build the cybertrain application into a native binary (cybertrain build)"
  task build: :environment do
    Cybertrain::Rails::Tasks.cli("build")
  end

  desc "Run the cybertrain server in the foreground (dist binary; cybertrain server in development)"
  task server: :environment do
    Cybertrain::Rails::Tasks.server
  end

  desc "Apply the cybertrain application's pending migrations"
  task migrate: :environment do
    Cybertrain::Rails::Tasks.migrate
  end

  desc "Write app/ctrain/db/schema.rb from the database shared with Rails (cybertrain db schema)"
  task schema: :environment do
    Cybertrain::Rails::Tasks.schema
  end

  # db:migrate and db:rollback run this after their own work.
  task schema_after_migrate: :environment do
    Cybertrain::Rails::Tasks.schema_after_migrate
  end

  desc "Run the cybertrain application's tests (cybertrain test)"
  task test: :environment do
    Cybertrain::Rails::Tasks.cli("test")
  end

  # assets:precompile runs this; it builds only when
  # config.cybertrain.build_on_precompile is true.
  task build_on_precompile: :environment do
    Rake::Task["ctrain:build"].invoke if Cybertrain::Rails.config.build_on_precompile
  end
end

# Declared as a prerequisite whether or not the asset pipeline's railtie
# has defined the task yet (railties load their tasks in any order).
task "assets:precompile" => "ctrain:build_on_precompile"

# With a shared database, Rails' migrations change the tables cybertrain
# makes its models from: refresh app/ctrain/db/schema.rb after them (in
# development, when config.cybertrain.schema_after_migrate is on).
# Active Record's railtie defines these tasks before this file loads when
# it is required first (rails/all, active_record/railtie); without them
# there is nothing to follow.
%w[db:migrate db:rollback].each do |name|
  next unless Rake::Task.task_defined?(name)

  Rake::Task[name].enhance do
    after = Rake::Task["ctrain:schema_after_migrate"]
    after.reenable
    after.invoke
  end
end
