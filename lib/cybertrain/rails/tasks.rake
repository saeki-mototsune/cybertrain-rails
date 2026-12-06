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
