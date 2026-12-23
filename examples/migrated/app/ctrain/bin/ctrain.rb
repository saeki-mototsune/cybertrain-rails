# The framework without its optional subsystems. Add the ones the
# application uses after it, here and in bin/db.rb: cybertrain/jobs,
# cybertrain/streams, cybertrain/feeds, cybertrain/mailer (and
# cybertrain/mailer/later), cybertrain/cache, cybertrain/rate_limit;
# or require "cybertrain" for all of them. `generate job` and
# `generate authentication` add theirs; `spin run gen` names the
# line a view's helper needs. cybertrain/telemetry (error reports
# to a collector) goes here only.
require "cybertrain/core"
require_relative "../gen/views"      # embedded build: sets CYBERTRAIN_ENV=production by default
require_relative "../config/app"     # so it comes before the config
require_relative "../gen/app"
require_relative "../gen/migrations"

# Tasks: lib/tasks/*.rake (Rake's namespace, desc and task; `cybertrain
# generate task NAME ACTION` writes one), which gen/app.rb loads, run as
# `./ctrain NAME ARGS...` with Cybertrain::DB connected (pool of 1);
# `./ctrain -T` lists them.

exit(Cybertrain::Main.run("ctrain", ARGV,
                          router: Gen::Routes.build(Cybertrain::Router.new),
                          url_resolver: Gen::Routes.url_resolver,
                          views: Gen::Views::SOURCES))
