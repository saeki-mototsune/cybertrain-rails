# cybertrain-rails

Run part of a Rails application's requests in a cybertrain application.

cybertrain compiles an application into one native binary with its own HTTP
server: there is no Rack interface and nothing to load into a Ruby process.
So this gem keeps the cybertrain application beside the Rails one, in
`app/ctrain`, and lets `config/routes.rb` say which requests go there. A
route declared with `cybertrain` points at a small reverse proxy, which
forwards the request to the cybertrain server over loopback HTTP and streams
the response back. Everything else (sessions, assets, the rest of the
routes) stays Rails'.

```
browser ──> Rails (Puma) ──┬── Rails controllers
                           └── cybertrain routes ──HTTP──> app/ctrain binary (127.0.0.1:3100)
```

## Setup

Requirements: Rails 7.1 or newer, and the `cybertrain` command (`gem install
cybertrain`; the first command that needs Spinel installs it, `cybertrain
doctor` checks the toolchain).

```ruby
# Gemfile
gem "cybertrain-rails", github: "saeki-mototsune/cybertrain-rails"
```

```sh
bundle install
bin/rails generate cybertrain:install   # cybertrain new ctrain, in app/
```

The generator creates the cybertrain application in `app/ctrain`, writes
`config/initializers/cybertrain.rb` and adds a commented-out route. Work in
`app/ctrain` with the cybertrain CLI as usual:

```sh
cd app/ctrain
cybertrain generate scaffold article title:string body:text
cybertrain db migrate
```

Or from Rails, which also routes the new pages to cybertrain:

```sh
bin/rails generate cybertrain:scaffold article title:string body:text
# runs `cybertrain generate scaffold article ...` in app/ctrain, then adds
#   cybertrain "/articles"
# to config/routes.rb for each `resources` route cybertrain added
bin/rails ctrain:migrate
```

The arguments are cybertrain's (`cybertrain help` lists the field types);
`--skip-route` leaves config/routes.rb alone. With a shared database the
migration is cybertrain's: after `ctrain:migrate`, run
`bin/rails db:schema:dump` so Rails' `db/schema.rb` has the table too.

## Routes

```ruby
# config/routes.rb
Rails.application.routes.draw do
  resources :users                      # Rails

  # /articles and everything under it, every HTTP method
  cybertrain "/articles"

  # only these routes; Rails matches them, cybertrain answers
  cybertrain do
    get  "/feed/:id", as: :feed
    post "/ingest"
    all  "/reports"                     # the path and everything under it
  end

  # an API whose cybertrain routes are written without the prefix
  cybertrain "/api/v2", strip_prefix: true
end
```

Each one is an ordinary Rails route whose endpoint is the proxy, so it shows
in `bin/rails routes`, works inside `scope` and `constraints`, and has a path
helper (`articles_path`, `feed_path(3)`).

A format after the path goes with it: `cybertrain "/articles"` and `all
"/reports"` also take `/articles.json` and `/reports.csv`, and `/articlesx`
stays Rails'. A Rails route for `/articles.json` must be drawn before
`cybertrain "/articles"` to keep it. Two kinds of path take no format: one
that ends in a dynamic segment or a glob (`cybertrain "/:username"` would take
`/robots.txt`; draw `"/users/:id.:format"` in a block where you want it), and
`cybertrain "/api/v2", strip_prefix: true`, where nothing would be left of the
path.

The path is forwarded as Rails received it: `/articles/1` reaches the
cybertrain application as `/articles/1`, so its `config/routes.rb` uses the
same paths (`resources :articles`). cybertrain has no mount point, so with
`strip_prefix: true` the links it writes lack the prefix; use that for APIs,
not for pages.

## The headers Rails adds

A Rails controller's response gets headers no controller sets:
`config.action_dispatch.default_headers` (`X-Frame-Options`,
`X-Content-Type-Options`, `Referrer-Policy`... and whatever the application
merged in, such as a `Permissions-Policy`), and, from `Rack::ETag` and
`Rack::ConditionalGet` in Rails' middleware, a weak `ETag` and a 304 for a
matching `If-None-Match`. A proxied response gets them too:

**Default headers.** The proxy adds each of the application's
`default_headers` to the response unless the cybertrain server sent a
header of that name itself (names compared without case): what the server
sends wins, as a controller's own `response.headers[...]` does. So where
cybertrain sets one of them to another value (its own
`Permissions-Policy`, say), the response carries cybertrain's; drop it in
the cybertrain application to get Rails'. `config.cybertrain.default_headers
= false` turns this off; a Hash adds those headers instead of Rails'.

**ETag.** The proxy streams the body as it arrives, and `Rack::ETag` digests
only a body it can hold whole (one that responds to `to_ary`), so a
proxied response has no `ETag` and never gets a 304. Draw the route with
`etag: true` to get them:

```ruby
cybertrain do
  get "/api/v1/rates", etag: true       # this route
  get "/api/v1/feed"                    # streamed, no ETag
end

cybertrain "/api/v2", etag: true        # every route under it
```

On such a route the proxy reads the body whole before handing it to Rails,
when it is what `Rack::ETag` would digest and small: a 200 or 201 with no
`ETag` or `Last-Modified` of its own, a `Content-Length` of at most
`config.cybertrain.etag_max_bytes` (1 MiB; `etag: 50_000` sets a route's
own limit in bytes), and not `text/event-stream`. `Rack::ETag` then adds
`ETag: W/"<the first 32 hex digits of the body's SHA-256>"` and
`Cache-Control: max-age=0, private, must-revalidate`, and
`Rack::ConditionalGet` answers a matching `If-None-Match` with an empty
304, exactly as for a controller that rendered the same bytes. Any other
response is streamed as on a route without `etag:`, with no ETag: a larger
body, one sent chunked without a length (it may never end), an event
stream. The server still renders the whole body for a request that ends
in a 304; only the bytes to the browser are saved. A `HEAD` request gets
no ETag (the server sends no body to digest). A server that fails part way
through a body being read whole is a 502 (`BadGateway`), as one that fails
before the headers.

To check that a moved route answers with the same headers as the
controller it replaced, see `assert_headers_match_rails` under "Testing
through Rails".

## WebSocket

A `cybertrain` route takes WebSocket connections too: cybertrain's stream
endpoint, and an endpoint of the application's own. Route the endpoint's
path and `turbo_stream_from ..., ws: true`, or a page's own
`new WebSocket(...)`, works through Rails:

```ruby
cybertrain "/cybertrain/stream"
```

The proxy makes the handshake with the cybertrain server, with the headers
any forwarded request has (`forward_headers` included). An answer other
than a 101 goes back as an ordinary response. After a 101 it takes the
browser's connection from the Rails server (Rack's full hijack) and passes
bytes both ways, reading no frame: pings, the close handshake and message
limits stay between the browser and cybertrain. The proxy passes `Origin`
on and does not check it; cybertrain's stream endpoint is guarded by the
signed token in its URL.

**Threads.** The Rails server's thread is free again once the handshake is
done (an open `EventSource`, as any streamed response, keeps one until it
ends). One thread per Rails process, started by the first connection, moves
the bytes of all of them, sharing the process's interpreter lock with the
threads that run Rails. Measured on one machine (Ruby 3.3): open idle
connections used no measurable CPU and less than 20 KB of memory each; with
400 open, passing one message on took about 0.6 ms of CPU, and one message
to each of 1000 took 20 ms. A browser that reads slowly slows its
own connection down, and no memory fills up behind it; one that takes
nothing for 30 seconds is dropped.

**Limits.** Each connection takes two file descriptors, so a Rails process
relays at most `config.cybertrain.websocket_max_connections` (400, for the
usual `ulimit -n` of 1024) and answers a handshake past it with 503; 0
refuses them all. Raise both together. cybertrain has its own limit
(`stream_max_connections`, 1000).

**Restarts.** Open connections do not hold up Puma's stop or restart: they
end with the process, and it is for the page to open a new one (Turbo does
not reopen a WebSocket it lost; an `EventSource` reconnects by itself).

**Servers.** It needs a Rails server with `rack.hijack`: Puma (6, 7 and 8
tested, over TLS too), and Unicorn and Falcon over HTTP/1.1 (tried by
hand). On one without it, such as WEBrick, a handshake is answered 501. A
front proxy must pass `Upgrade` and `Connection` on to Rails; to spare
Rails the connections altogether, route the path to the cybertrain port
there.

## Signed-in users

The cybertrain application has its own cookies and secrets, so it cannot
open Rails' session cookie. Three things let Rails' authentication reach it
anyway.

**Guard the routes in Rails.** A `cybertrain` route is a Rails route, so
whatever guards routes guards it before the request is forwarded:

```ruby
# Devise
authenticate :user, ->(user) { user.admin? } do
  cybertrain "/admin/reports"
end

# Rails 8's authentication generator (a signed session_id cookie)
constraints ->(request) { Session.exists?(id: request.cookie_jar.signed[:session_id]) } do
  cybertrain "/dashboard"
end
```

**Tell cybertrain who it is.** `config.cybertrain.forward_headers` adds
headers Rails computes for each forwarded request:

```ruby
# config/initializers/cybertrain.rb
Rails.application.config.cybertrain.forward_headers = {
  # Rails 8's authentication generator
  "X-User-Id" => ->(request) { Session.find_by(id: request.cookie_jar.signed[:session_id])&.user_id },
  # Devise / Warden
  "X-User-Email" => ->(request) { request.env["warden"]&.user&.email }
}
```

```ruby
# app/ctrain/app/controllers/reports_controller.rb
user_id = request.header("x-user-id").to_s   # "" when Rails sent none
```

Each callable gets the `ActionDispatch::Request` and returns the value, or
nil to send no such header. A header of one of these names that the
browser sent is always dropped first, so the value cybertrain reads is
Rails' own; that holds as long as nothing but Rails reaches the cybertrain
port (it listens on 127.0.0.1 by default). A value with a line break is
refused.

**Share part of the session.** `config.cybertrain.forward_session` names the
session keys cybertrain may read. Rails sends them signed, and a concern in
the cybertrain application checks and reads them:

```ruby
# config/initializers/cybertrain.rb
Rails.application.config.cybertrain.forward_session = %w[user_id locale]
```

```ruby
# app/ctrain/app/controllers/application_controller.rb
class ApplicationController < Cybertrain::Controller
  include RailsSession
end

# in an action of any controller
user_id = rails_session["user_id"]   # "" when Rails sent none
```

Every value is a String, and a missing one is `""`, which is true in a
condition: ask `rails_session.key?("user_id")` where Rails code said
`if session[:user_id]`.

`cybertrain:install` writes the concern
(`app/ctrain/app/controllers/concerns/rails_session.rb`). For an application
made before it did, run `bin/rails generate cybertrain:rails_session`. The file
is a copy, yours to read and change; run the generator again to replace it.

Rails 8's authentication generator and Devise do not keep the user's id
under a plain session key. A Hash in the list adds values Rails computes:

```ruby
Rails.application.config.cybertrain.forward_session = [
  "locale",
  { "user_id" => ->(request) { request.env["warden"]&.user&.id } }   # Devise
]
```

Use it instead of `forward_headers` when:

- code being moved reads several `session[...]` values (list the keys, and
  write `rails_session["locale"]` for `session[:locale]`);
- something besides Rails can reach the cybertrain port, such as a front
  proxy that routes `/cable` or an event stream straight to it, or a server
  listening on more than 127.0.0.1. A plain `X-User-Id` from there would be
  believed; `rails_session` is empty unless Rails signed it. (Such a request
  carries no session at all: Rails has not seen it.)
- cybertrain's own tests need a signed-in user (below).

What to know:

- **Read-only.** Nothing cybertrain does changes Rails' session, and its own
  `session` is separate. To write to Rails' session, send the browser to a
  Rails route that does it.
- **Only the listed names are sent**, as text: strings, symbols, numbers,
  `true` and `false` (`"true"`, `"false"`). `nil` is left out. An Array, a
  Hash, a Time or a record raises `Cybertrain::Rails::Error` naming the key:
  forward a computed value (an id) in its place. So does a header over 8 KiB.
- **Reading does not start a session.** A visitor without one gets no
  header and no cookie. For one who has a session it is loaded, as by any
  controller that reads it, so Rails' cookie store sends its cookie again.
- **WebSocket handshakes carry it too**, when Rails relays them. It is
  checked once, at the handshake.
- **Signed, not encrypted.** The `X-Cybertrain-Rails-Session` header carries
  the values in Base64 with an HMAC-SHA256, good for 60 seconds. If the two
  servers talk over a network others can read, so can the values be. The
  proxy always drops a header of that name that the browser sent.
- **The key** is derived from Rails' `secret_key_base` for this use alone and
  reaches cybertrain as `CYBERTRAIN_RAILS_SESSION_KEY` in every server this
  gem starts (development, `ctrain:server`, the Puma plugin, tests). A server
  started any other way needs that variable; this prints its value, which is
  a secret:

  ```sh
  bin/rails runner 'puts Cybertrain::Rails.config.forward_session_key'
  ```

  It changes when `secret_key_base` does, so restart cybertrain then. With a
  missing or different key every session reads empty and cybertrain logs
  `Rails' session refused: ...` with the reason.

In cybertrain's own tests, sign a session yourself:

```ruby
# app/ctrain/test/test_helper.rb, above the requires
ENV["CYBERTRAIN_RAILS_SESSION_KEY"] ||= "test"

# in a test
get "/reports", headers: { RailsSession::HEADER => RailsSession.sign({ "user_id" => "5" }) }
```

## Development

`bin/rails server` is all there is to run. The first request to a
cybertrain route starts `cybertrain server 3100` in `app/ctrain` (the CRuby
preview answers at once, the compiled binary takes the port when its build
finishes) and the proxy waits for it, up to `boot_timeout`. The server is
stopped when Rails exits. `rails console` and rake tasks never start it.
If a cybertrain server is already listening on the port (you started it
yourself to watch its output), that one is used.

Rails' log shows each forwarded request after Rails' own `Started` line:

```
Started GET "/articles/1" for 127.0.0.1 at 2026-12-06 15:00:00 +0900
  Proxied GET /articles/1 to cybertrain 127.0.0.1:3100 -> 200 OK in 4.2ms
```

The time is to the response's headers (the body streams afterwards). The
line comes from the `request.cybertrain` notification (payload: `method`,
`path`, `upstream_path`, `host`, `port`, `status`, and `exception` when it
failed), which an APM or metrics subscriber can read as well;
`start_server.cybertrain` (`command`, `dir`, `port`, `pid`) marks the
server starting. Pass the request id along: the proxy sends Rails'
`X-Request-Id` and cybertrain logs the same id.

When the server cannot be reached, the proxy raises
`Cybertrain::Rails::BadGateway` (502) or `Cybertrain::Rails::Unavailable`
(503), so Rails treats it like a controller's error: the debug page in
development, `public/502.html` / `public/503.html` in production (add them;
Rails' default `public/` has neither), and your error reporter.

`config.cybertrain.on_unreachable` answers in the error's place: a callable
given the Rack env and the error, returning a Rack response (or nil to let
the error be raised after all). An API can answer in its own error format:

```ruby
# config/initializers/cybertrain.rb
Rails.application.config.cybertrain.on_unreachable = lambda do |env, error|
  Rails.error.report(error, handled: true)
  [503, { "content-type" => "application/json" }, [{ error: "unavailable" }.to_json]]
end
```

and while a Rails controller for the same path still exists (a route being
moved to cybertrain), the request can go on to it: a response with
`"x-cascade" => "pass"` makes Rails' router try the routes drawn after the
cybertrain one.

```ruby
# config/routes.rb
cybertrain { get "/api/news" }          # cybertrain answers...
get "/api/news", to: "news#index"       # ...Rails does while it is down

# config/initializers/cybertrain.rb
Rails.application.config.cybertrain.on_unreachable = lambda do |env, error|
  Rails.logger.warn("cybertrain is down, Rails answers #{env["PATH_INFO"]}: #{error.message}")
  [404, { "x-cascade" => "pass" }, []]
end
```

With no later route for the path, a passed request is Rails' 404. The
callable is asked only before any of the response has reached Rails (nothing
listening, a closed connection, a timeout waiting for the headers, or, on
an `etag: true` route, a body read whole that failed part way), never
for a response the server gave, whatever its status; the request's log line
and `request.cybertrain` event name the error either way. The request's
body is rewound before the callable and again after it, so the callable and
the Rails controller the request is passed to each read it from the start.
That needs an input that can rewind, which Puma's and Rails' are; the proxy
keeps no copy of a body it streams, so an input that cannot (Rack 3 allows
one) is left where the failed request read it to.

**Pass only requests that are safe to answer twice.** "Did not take" is what
the proxy saw, not what the server did: when the wait for the headers times
out, or the connection closes without a response, the cybertrain
application may already have processed the request (the row is inserted,
the mail is sent), and a Rails controller given the same `POST` does it
again. Passing a `GET` on is safe; for the others, look at the request
(`env["REQUEST_METHOD"]`) and answer an error, or return nil.

The callable is asked for every `Cybertrain::Rails::Error` the request
ends in, not only a server that is down: `BadGateway`, `Unavailable`, and
the plain `Error` of a mistake in the configuration (a shared database
cybertrain cannot use, a missing `app/ctrain`, a `forward_headers` value
with a line break, a `forward_session` value that cannot be sent). Answering those from Rails hides them, so report the
error as the examples do, or return nil unless it is one of the two
(`error.is_a?(Cybertrain::Rails::BadGateway)`).

A request is sent to the server once. The proxy waits `open_timeout` to
connect and `read_timeout` for the headers, and does not try again
(Net::HTTP's own retry of idempotent requests is off), so a server that
hangs holds a Rails thread for at most the two together: lower them from
the defaults (5 and 60 seconds) when the cybertrain routes answer quickly
and something else can answer in their place.

## Production

Build the binary, then run it as a process of its own beside Rails:

```sh
bin/rails ctrain:build      # cybertrain build in app/ctrain -> app/ctrain/dist/ctrain
bin/rails ctrain:migrate    # dist/ctrain migrate
bin/rails ctrain:server     # exec dist/ctrain server on 127.0.0.1:3100
```

For example in a Procfile:

```
web: bin/rails server
ctrain: bin/rails ctrain:server
```

Or let Puma run it, as Rails 8 runs Solid Queue inside Puma:

```ruby
# config/puma.rb (bin/rails generate cybertrain:install adds this line)
plugin :cybertrain if ENV["CYBERTRAIN_IN_PUMA"]
```

With `CYBERTRAIN_IN_PUMA=1`, Puma's main process starts `bin/rails
ctrain:server` once Puma has booted, starts it again when it exits (after
1s, then 2s, 4s... up to 30s while it keeps failing), and stops it when
Puma stops or restarts: one server for all of Puma's workers, and one
process to deploy (a Kamal or Docker image whose command is
`bin/thrust bin/rails server`). `cybertrain_command [...]` in
config/puma.rb changes the command.

With several Rails hosts, each runs its own cybertrain server beside it
(one per host, whichever way above starts it). That needs a database the
hosts share: on MySQL the hosts' cybertrain servers share jobs, streams,
scheduled tasks and WebSocket feeds as one application (each job runs once,
one host at a time runs the scheduled tasks and each feed, times come from
the database server's clock). On SQLite the database is a file on one host,
so keep to one. See cybertrain's configuration guide,
["MySQL"](https://www.cybertrain.dev/guide/configuration.html#mysql), for
what several servers need: connections against `max_connections`, uploads
in S3-compatible storage, and the first user created before you scale out.

`config.cybertrain.build_on_precompile = true` makes `assets:precompile`
build the binary too (the machine that precompiles then needs Spinel).
The binary reads its own settings from the environment
(`CYBERTRAIN_SECRET_KEY_BASE` and the rest, see cybertrain's configuration
guide); `config.cybertrain.env` adds variables to what `ctrain:server` and a
development server get. A value that responds to `call` is computed when
the server's environment is built, with the application booted, so the
binary's secret can come from Rails' own instead of a second secret to
deploy:

```ruby
Rails.application.config.cybertrain.env["CYBERTRAIN_SECRET_KEY_BASE"] = lambda do
  Rails.application.key_generator.generate_key("cybertrain secret_key_base", 32).unpack1("H*")
end
```

## Sharing Rails' database

cybertrain can use the database Rails manages, so its models read and write
the tables Rails' migrations made:

```ruby
# config/initializers/cybertrain.rb
Rails.application.config.cybertrain.database = :primary   # a database of config/database.yml
```

The server this gem starts, `ctrain:server`, `ctrain:migrate` and
`ctrain:schema` then get the variable cybertrain reads its database from,
built from Rails' configuration for the current environment (database.yml,
or `DATABASE_URL`), without Rails connecting:

| Rails' adapter | cybertrain gets | cybertrain application built with |
| --- | --- | --- |
| `sqlite3` | `CYBERTRAIN_DATABASE`: the file's absolute path | `require "cybertrain"` (the default) |
| `mysql2`, `trilogy` | `DATABASE_URL`: `mysql://USER:PASSWORD@HOST:PORT/NAME?ssl_mode=...` | `require "cybertrain/mysql"` (`cybertrain new --database=mysql`) |
| `postgresql` and others | refused: cybertrain has no driver for them | |

`bin/rails generate cybertrain:install` does this when Rails' primary
database is SQLite or MySQL: it makes the cybertrain application for the
same database and writes the line above (`--skip-database` keeps
cybertrain on a database of its own). An application built for the other
database is refused with the line to change in `app/ctrain/bin/NAME.rb` and
`bin/db.rb`.

### The schema: Rails owns it

cybertrain compiles its models from `app/ctrain/db/schema.rb`. With a
shared database, write migrations in Rails as usual and let cybertrain read
the result:

```sh
bin/rails generate migration CreateArticles title:string body:text
bin/rails db:migrate          # in development, also runs ctrain:schema
bin/rails ctrain:schema       # cybertrain db schema: app/ctrain/db/schema.rb from the database
```

`ctrain:schema` runs `cybertrain db schema`, which dumps the database as it
is (cybertrain's guide, "Taking over a database Rails created"): Rails'
types, datetimes, booleans and json columns read as they are, a table
without an integer `id` (a join table, `id: :uuid`) gets no model, and the
Rails versions in `schema_migrations` (the same table in both) show as
`applied (no file)` in `cybertrain db status`. After `db:migrate` and
`db:rollback` in development it runs on its own
(`config.cybertrain.schema_after_migrate = false` turns that off); a failure
there is a warning, since the migration has already run.

cybertrain keeps its own services in tables named `cybertrain_*` (jobs,
cache, streams, feeds, leases, the scheduler). They are created in the shared
database when first used, and this gem keeps them out of Rails'
`db/schema.rb` (`ActiveRecord::SchemaDumper.ignore_tables`).

Migrations written in `app/ctrain/db/migrate` still run with
`ctrain:migrate`, on the shared database; run `bin/rails db:schema:dump`
afterwards so Rails' `db/schema.rb` sees the change. Keeping all of them in
Rails is simpler.

### MySQL

- cybertrain connects over TCP: a database.yml entry with only `socket:`
  is refused; give it `host: 127.0.0.1`. Without a host, `127.0.0.1` is
  used.
- cybertrain verifies the server's certificate or uses no TLS at all, and
  the latter only to localhost or a private address. Rails' `ssl_mode`
  maps as: `DISABLED` to `disabled`; `REQUIRED`, `VERIFY_CA`,
  `VERIFY_IDENTITY` to `verify`; unset or `PREFERRED` (mysql2's default) to
  `disabled` for a local or private host and `verify` for any other.
- `connect_timeout`, `read_timeout` and `write_timeout` are passed on.
- To use another URL, set `config.cybertrain.env["DATABASE_URL"]`, which
  wins over the generated one.

### What sharing does not do

- `ctrain:test` (`cybertrain test`) builds its test database from
  cybertrain's own migrations only, so the tables Rails owns are missing
  there. Testing cybertrain code against them needs a change in
  CyberTrain (loading `db/schema.rb` into the test database); until then
  test it through Rails (see "Testing through Rails").
- Each process has its own connection pool. On SQLite both use WAL and
  wait on locks, as two Rails processes would; long write transactions on
  one side make the other wait.
- Table names are shared: a cybertrain `generate authentication` creates
  `users` and `sessions` tables, and its migration fails where Rails
  already has tables of those names. Use Rails' tables, or other names.

## Testing through Rails

Integration and system tests can go through cybertrain routes:

```ruby
# test/test_helper.rb
require "cybertrain/rails/test_help"

# test/integration/articles_test.rb
class ArticlesTest < ActionDispatch::IntegrationTest
  include Cybertrain::Rails::TestHelper

  test "the list shows a fixture" do
    get articles_path
    assert_response :success
    assert_match articles(:one).title, response.body
  end
end
```

The first such test starts the cybertrain application for the test
process, as `bin/rails server` does in development (`cybertrain server`,
with `CYBERTRAIN_ENV=test`), on a free port of its own, so a development
server on 3100 is never the one answering (`CTRAIN_TEST_PORT` picks the
port). With a shared database it uses Rails' test database (each parallel
worker's own one); without one, `cybertrain db migrate` brings cybertrain's
test database up to date first. The first run compiles the application,
which can take minutes; the wait allows 10. Parallel test processes start
their servers one after another (a lock file in the application's `tmp/`),
so the first compiles the application and the others start the binary it
built, where each used to compile it at the same time. A server that exits
before it answers (the application does not compile) fails that test at
once and every later one with the same error, without another build.

cybertrain is another process with its own connection, so it sees only
committed rows: including the module turns off transactional tests for
that class. Fixtures are then loaded and committed before each test, and
after it every row of every table is deleted (`clean_database!`, below),
so what one test created does not reach the next. Active Record's query
cache is off in these tests, so a count after a request sees what
cybertrain wrote.

cybertrain's test server leaves forgery protection off unless
`config/app.rb` assigns `csrf`, as Rails' test environment does, so a
`post` without a token is not a 403. A cybertrain release from before that
change checks the token there: add `c.csrf = false if c.test?` to
`config/app.rb`.

To test what the application does while the server is down (the 502, or
what `config.cybertrain.on_unreachable` answers), run the requests inside
`server_unreachable`:

```ruby
test "Rails answers while cybertrain is down" do
  Cybertrain::Rails::TestHelper.server_unreachable do
    get "/api/news"
    assert_response :success
  end
end
```

Inside the block nothing listens where the proxy connects, and the proxy
starts no server, so each request fails at once with `BadGateway`. It works
in any test class (no `include`, no server needed) and in any order with
the tests that do use the server: one this process has started keeps
running and answers again after the block. Do not point `config.port` at a
dead port yourself: once a test has started the server, the proxy would
wait `boot_timeout` (ten minutes here) for it to come back. The setting is
the process's, so with tests parallelized over threads the other threads'
requests fail during the block too (Rails' default, processes, is fine).

In Rails' test environment `ctrain:migrate` and the server run from
source with `CYBERTRAIN_ENV=test`, as in development.

### In the test process, without a compile

```ruby
# config/environments/test.rb
config.cybertrain.spec_mode = :inprocess
```

It needs cybertrain 0.7.0 or later. The cybertrain application is then loaded
into the test process, beside Rails, and run by the same Ruby: nothing is
compiled, no server is started,
a request to a cybertrain route is a method call, and a spec can use the
application's classes (`Article.create!`). The routes, `forward_headers`,
`forward_session`, the default headers, `etag: true`, the moved clock, and the
tests above work as with the server. `CYBERTRAIN_SPEC=server` (or
`inprocess`) wins over the setting, and `CYBERTRAIN_ROUTES=off` over both.

**A pass in process does not accept the compiled program.** The same source
runs there under CRuby, which takes Ruby that Spinel does not compile, or
compiles to something else, and with Rails' core extensions loaded:
`title.truncate(20)` or `name.present?` in `app/ctrain` works in process and
may not compile. Keep a run with `CYBERTRAIN_SPEC=server` in CI, and
let that one decide whether a page moves.

The framework comes from the application's own lock file (`cybertrain spin
flags`). Without the CLI, name the directories of the framework and its
`spinel-*` packages in `CYBERTRAIN_LOAD_PATH` (separated as in `PATH`) or
`config.cybertrain.spec_load_path`. `gen/` is written again first when it is
stale. The application's files are loaded with Rails' bundle, so a library
that Ruby ships as a gem must be in it (`net-smtp`, which Action Mailer
brings; `prism` on Ruby 3.2).

**Which class wins.** `Article` can be one class only: cybertrain's. Rails'
own `app/models/article.rb`, when it is still there, is not loaded, and is
named on stderr once. `Admin::ReportsController` is, when cybertrain has no
class of that full name. These stay Rails', and cybertrain's get the prefix
`Cybertrain` in specs: `ApplicationController`, `ApplicationRecord`,
`ApplicationJob`, `ApplicationMailer`, `ApplicationHelper`, `I18n` and the
like, and what you add (a concern or a class both sides still need):

```ruby
config.cybertrain.spec_keep_rails = %w[Authentication Current]
```

A controller of which only some actions moved is one of those: with
`cybertrain do get "/articles" end` and Rails' own route to
`articles#show`, both sides need their `ArticlesController`. Name it (for
`Admin::ArticlesController`, name `Admin`). Until then a request to the Rails
route is an error that says so. A spec that describes a kept class tests
Rails': `describe ArticlesController` passes whatever the moved actions do, and
the first such group is named on stderr. Test those with request specs, or
describe `CybertrainArticlesController`; `cybertrain: false` on the group says
that Rails' is meant. `describe ApplicationHelper` is the same.

An initializer that loads a leftover file is an error that names the file.

**In Minitest**, Active Job's and Action Mailer's assertions see Active Job's
queue only: `assert_no_enqueued_jobs` says nothing about a job cybertrain
enqueued. In RSpec they count both ("RSpec").

**The database.** With `config.cybertrain.database` cybertrain connects to
Rails' test database as it is (each parallel worker's own). Without it,
cybertrain's test database is made afresh, `storage/test.sqlite3` or, in
parallel processes, `storage/test-N.sqlite3`; `after_test` empties it as it
empties Rails'. On MySQL, `config.cybertrain.env`'s `DATABASE_URL` names it,
and must name another one for each parallel process. Because it is emptied,
Rails' test database is accepted only when it says that it is one:
`environment` is `test` in its `ar_internal_metadata` table, as
`bin/rails db:test:prepare` writes it.

On a SQLite file that both sides share, Rails and cybertrain take turns: a
browser's request waits while the test runs an Active Record statement, and
the other way round. One side cannot be asked for something while the other
has a transaction open, so this ends in an error after 4 seconds that names
the line the transaction began at:

```ruby
Article.transaction do
  Article.create!(title: "x")
  visit "/articles"   # waits for the transaction, which waits for the page
end
```

MySQL, and a database of cybertrain's own, need no turns.

**Errors.** What a cybertrain action raises is raised into the test, as a
Rails controller's exception is with `config.action_dispatch.show_exceptions`
`:rescuable` or `:none`. With `:all` the answer is the test server's (500,
"Internal Server Error"), and the exception goes to stderr. A client's
fault (a missing parameter) is its 400 in each case; an RSpec controller spec
raises it, as Rails' does.

An event stream or a WebSocket raises an error that says to run the spec
with `CYBERTRAIN_SPEC=server`. With `show_exceptions` `:all` Rails renders
this error, and any other of the mode's, as its 500 page; the message is then
on stderr.

`config.cybertrain.env`'s variables are set in the test process, over those
it was started with, as they are for the server: the application may read
them while it answers. Rails sees them too. A database's are not set.

### Comparing headers with the Rails controller

When a route moves from a Rails controller to cybertrain, the body is easy
to compare and the headers are easy to miss (a lost `ETag`, a different
`Permissions-Policy`). Keep the controller's route drawn after the
cybertrain one, and `assert_headers_match_rails` sends the request to each:

```ruby
# config/routes.rb
cybertrain { get "/api/v1/rates", etag: true }
get "/api/v1/rates", to: "rates#index"

# test/integration/rates_test.rb
class RatesTest < ActionDispatch::IntegrationTest
  include Cybertrain::Rails::TestHelper

  test "the cybertrain route answers with Rails' headers" do
    assert_headers_match_rails(ignore: %w[vary]) { get "/api/v1/rates" }
  end
end
```

The block runs twice, first with the cybertrain routes switched off (the
controller answers), then on; the assertion fails with each difference in
the status or a header (`etag: Rails "W/\"…\"", cybertrain none`), and
`response` is cybertrain's afterwards. `Date`, `Server`, `Content-Length`,
`X-Request-Id`, `X-Runtime` and `Set-Cookie` differ between any two
responses and are not compared; `ignore:` leaves out more. Rails'
controllers also send `Vary: Accept, X-Requested-With` (the format may come
from `Accept`), which a proxied response has only if cybertrain sends it.
The request is made twice, so use it for requests that change nothing. In
RSpec, `Cybertrain::Rails::TestHelper.header_mismatches` returns the
differences as an Array:

```ruby
it "answers with Rails' headers", cybertrain: true do
  mismatches = Cybertrain::Rails::TestHelper.header_mismatches(ignore: %w[vary]) do
    get "/api/v1/rates"
    response
  end
  expect(mismatches).to be_empty
end
```

### Cleaning up

After each test that includes the module (and each RSpec example tagged
`cybertrain: true`), `Cybertrain::Rails::TestHelper.clean_database!` deletes
every row of every table of `ActiveRecord::Base`'s database, with foreign
keys unchecked meanwhile, except `schema_migrations`,
`ar_internal_metadata` and cybertrain's own `cybertrain_*` tables (its jobs
and cache, which the running server uses). Rows are deleted, not
truncated; fixtures are inserted again before the next test, transactional
or not.

```ruby
# test/test_helper.rb or spec/rails_helper.rb
Cybertrain::Rails::TestHelper.keep_tables = %w[countries]  # reference data a migration filled
Cybertrain::Rails::TestHelper.cleanup = nil                # you clean up yourself (DatabaseCleaner)
Cybertrain::Rails::TestHelper.cleanup = :transaction       # in process only: rolled back, which is faster
```

With `cleanup = nil` nothing is deleted; the tests still run outside
transactions, so a DatabaseCleaner set up for them must use `:deletion` or
`:truncation`, not `:transaction`. Only `ActiveRecord::Base`'s database is
cleaned: with several, clean the others yourself. In process,
`Cybertrain::Rails::InProcess.clean_database!` empties cybertrain's own
database, its jobs and its cache too: with `cleanup = nil`, call it after each
example.

`:transaction` is not for a real browser, whose requests come from another
thread, nor, with a shared database, for tests that write through Active
Record: both are errors that say so.

Rows made once for a group (`before(:all)`, `before(:suite)`) are deleted
after its first example. Make them in `before(:each)`, or name tables of
reference data in `keep_tables`.

### RSpec

The specs written for a Rails feature can run, unchanged, on the cybertrain
code that replaced it.

```ruby
# spec/rails_helper.rb
require "rspec/rails"
require "cybertrain/rails/rspec"

RSpec.configure do |config|
  # The specs of the rewritten feature, tagged without editing them.
  config.define_derived_metadata(file_path: %r{/spec/(requests|system)/articles}) do |metadata|
    metadata[:cybertrain] = true
  end
end
```

or tag a group or an example yourself (`describe "Articles", cybertrain:
true`). A tagged example starts the server first (once for the process, as
above), runs outside rspec-rails' transaction, so the rows it creates,
FactoryBot's included, are committed and cybertrain sees them, and is
cleaned up after. Untagged examples keep `use_transactional_fixtures`.

Leave the Rails code and its route in place while you compare, the route after
the cybertrain one:

```ruby
# config/routes.rb
cybertrain "/articles"
resources :articles   # the controller it replaced
```

With `config.cybertrain.spec_mode = :inprocess` (above) one suite then runs
three ways:

```sh
CYBERTRAIN_ROUTES=off bundle exec rspec                          # Rails' code
bundle exec rspec                                                # app/ctrain, in the rspec process
CYBERTRAIN_SPEC=server bundle exec rspec spec/requests spec/system   # app/ctrain, compiled
```

- **Rails' code**: before the move, and to tell a spec that was always broken
  from one the move broke.
- **In process**: while you work. It starts in seconds, runs model and
  controller specs too, and a failure has a backtrace into `app/ctrain`.
- **Compiled**: before the page goes live, and in CI. The first run compiles
  the application (minutes).

[examples/migrated](examples/migrated) is a Rails application moved this way,
with the spec files it had before, and CI runs it with each command.

`CYBERTRAIN_ROUTES=off` (or `0`, `false`; `config.cybertrain.routes_enabled
= false`) turns every `cybertrain` route into a pass to the routes drawn
after it, before anything else: no server is started, the tag changes
nothing (transactions stay on, nothing is cleaned up), and a module
included in a Minitest class does nothing either. With no later route, a
path is Rails' 404. The switch works outside tests too, in development.

What each type of spec gets:

| Type | In process | Compiled |
| --- | --- | --- |
| request, system, feature | cybertrain answers; needs the tag. Real browsers work | the same, through the server |
| model | cybertrain's class, with FactoryBot, shoulda-matchers and `raise_error(ActiveRecord::RecordInvalid)` | no: the class is Rails' |
| controller | `get`, `post`... go through the whole application: middleware, `before_action`, views (always rendered). `assigns`, `render_template`, `redirect_to`, `session`, `flash`, `cookies` work; `controller` can be stubbed | no |
| mailer, job | cybertrain's class | no |
| helper | `helper` is the object cybertrain's views have, without Action View's helpers, so `tag.span` left in a moved helper fails. Its `SafeString` needs `.to_s` before `include` | no |
| view, routing | no: they test Rails' own views and routes | no |

A group described by a class of `app/ctrain` is tagged by itself. View and
routing specs have nothing of cybertrain's to test: leave them out while the
routes are on, with any example only Rails can pass, and cover the page with a
request spec:

```ruby
# spec/rails_helper.rb
RSpec.configure do |config|
  if Cybertrain::Rails.config.routes_enabled?
    config.filter_run_excluding type: ->(type) { %i[view routing].include?(type) }
    config.filter_run_excluding rails_only: true   # it "...", rails_only: true
    # or by name, without touching the spec file
    config.filter_run_excluding full_description: /GET #show raises for a missing article/
  end
end
```

Leaving an example untagged does not send it to Rails' controller: while the
routes are on, the request still goes to cybertrain.

**Jobs and mail, in process.** `have_enqueued_job` and `have_enqueued_mail`
without a class, and `assert_enqueued_jobs`, `assert_enqueued_emails`,
`assert_emails` and the like, count cybertrain's jobs and mail beside Active
Job's; `have_enqueued_job(NotifyJob).with(comment)`,
`perform_enqueued_jobs` and `ActionMailer::Base.deliveries` work.
`enqueued_jobs` read directly holds Active Job's only.

**shoulda-matchers** that work on cybertrain's models:
`validate_presence_of`, `validate_length_of` (`is_at_least`, `is_at_most`),
`validate_inclusion_of` (`in_array`), `validate_numericality_of`
(`only_integer`, `is_greater_than`), `validate_uniqueness_of` (`scoped_to`),
`allow_value`, `have_many`, `have_one`, `belong_to` (`dependent`,
`class_name`, `optional`, `required`) and `have_db_column`. Others are not
promised, among them `define_enum_for`, `validate_confirmation_of`,
`have_secure_password`, `have_one_attached`, `accept_nested_attributes_for`,
`have_db_index`, and `through:` and polymorphic associations.

**Not supported in process**, with an error that says so: `controller do ...
end`, `routes { ... }`, event streams and WebSockets (use
`CYBERTRAIN_SPEC=server`), `have_performed_job`, `assert_performed_with`,
`on_queue`, `at_priority`, `have_enqueued_mail(...).with(...)`,
`assert_enqueued_email_with`.

**Where cybertrain differs from Rails**, a spec differs too:

- a session value is a String (`session[:last_article_id]` is `"81"`);
- `Cybertrain::RecordNotFound` is a 404 only where the application rescues it,
  so a controller spec sees the 404 and no exception;
- a missing `belongs_to` parent is `errors[:article_id]`, "can't be blank";
- `Article.new.id` is 0, `[article] == Article.all` is false (`Article.all ==
  [article]` is true), and there is no `destroyed?`, `sum`, `minimum` or
  `maximum`.

**With the compiled server**, what looks inside the handling of a request
cannot pass, because it happens in another process:

- `assigns`, `render_template`, `expect_any_instance_of(ArticlesController)`
  and other expectations on the controller;
- `session[...]` in a request spec: cybertrain has its own session cookie, and
  only reads what `forward_session` sends of Rails'
  (the response's cookies and what the pages show can be checked);
- `ActionMailer::Base.deliveries`, `have_enqueued_job`, `have_enqueued_mail`
  for mail cybertrain sends and jobs it enqueues (check their effect, a row in
  `cybertrain_jobs` for instance, or test them in process).

Time helpers reach the server. The test server is started with
`CYBERTRAIN_TEST_CLOCK=1`, and while `travel_to` or `freeze_time` has moved
`Time.now` a second or more from the system clock, the proxy sends it as
`X-Cybertrain-Test-Time` (seconds since the epoch) and cybertrain handles
that request at that time, to the second. The header is read only by a
server in the test environment with that variable set (cybertrain refuses
the variable elsewhere), and the proxy drops a header of that name that the
browser sent. The clock is the server's, so it is moved for one request at
a time: parallel workers each have a server of their own.

## Rake tasks

| Task | Runs, in app/ctrain |
| --- | --- |
| `ctrain:build` | `cybertrain build` |
| `ctrain:server` | `dist/NAME server` (`cybertrain server PORT` in development and test), in the foreground |
| `ctrain:migrate` | `dist/NAME migrate`, or `cybertrain db migrate` in development and test, or before a build |
| `ctrain:schema` | `cybertrain db schema` on the shared database (above) |
| `ctrain:test` | `cybertrain test` |

## Configuration

In `config/initializers/cybertrain.rb` or `config/application.rb`:

| Setting | Default | |
| --- | --- | --- |
| `config.cybertrain.root` | `"app/ctrain"` | the cybertrain application |
| `config.cybertrain.host` | `"127.0.0.1"` | where its server listens |
| `config.cybertrain.port` | `CTRAIN_PORT`, else `3100` | |
| `config.cybertrain.spawn` | development only | start the server on the first request that needs it |
| `config.cybertrain.command` | see Rake tasks | the server command, as an Array |
| `config.cybertrain.cli` | `CTRAIN_CLI`, else `"cybertrain"` | the cybertrain executable |
| `config.cybertrain.env` | `{}` | extra environment for the server; a callable value is called when the server starts; nil (given or returned) sets no variable |
| `config.cybertrain.allowed_hosts` | the plain names in `config.hosts` | passed as `CYBERTRAIN_ALLOWED_HOSTS` |
| `config.cybertrain.preserve_host` | `true` | send the browser's `Host` upstream (else `host:port`) |
| `config.cybertrain.open_timeout` / `read_timeout` / `boot_timeout` | `5` / `60` / `120` | seconds: to connect, for the response (its headers, then each read of the body), and for a server the proxy started to answer |
| `config.cybertrain.build_on_precompile` | `false` | `assets:precompile` runs `ctrain:build` |
| `config.cybertrain.database` | `nil` | a database of database.yml cybertrain uses too (`:primary`; `true` is `:primary`) |
| `config.cybertrain.schema_after_migrate` | `true` | with a shared database, `db:migrate` and `db:rollback` run `ctrain:schema` in development |
| `config.cybertrain.forward_headers` | `{}` | headers Rails computes for each forwarded request (see "Signed-in users") |
| `config.cybertrain.forward_session` | `[]` | session keys, and `{name => callable}` for computed values, sent signed with each forwarded request (see "Signed-in users") |
| `config.cybertrain.on_unreachable` | `nil` | answers a request the server did not take, in place of the 502/503 error (see "Development") |
| `config.cybertrain.routes_enabled` | `CYBERTRAIN_ROUTES` (`off`, `0`, `false`: off), else `true` | off, each `cybertrain` route passes the request to the routes drawn after it (see "RSpec") |
| `config.cybertrain.default_headers` | `true` | add Rails' `config.action_dispatch.default_headers` to proxied responses, where cybertrain sent no header of that name; `false`: none; a Hash: these (see "The headers Rails adds") |
| `config.cybertrain.etag_max_bytes` | `1048576` | the largest body an `etag: true` route reads whole for `Rack::ETag` |
| `config.cybertrain.websocket_max_connections` | `400` | the most WebSocket connections one Rails process relays; past it 503; `0`: none (see "WebSocket") |
| `config.cybertrain.spec_mode` | `:server` | in the test environment, `:inprocess` runs the application inside the test process (see "In the test process, without a compile"); `CYBERTRAIN_SPEC` (`server`, `inprocess`) wins |
| `config.cybertrain.spec_keep_rails` | `[]` | with `:inprocess`, names that stay Rails' |
| `config.cybertrain.spec_load_path` | `CYBERTRAIN_LOAD_PATH`, else `cybertrain spin flags` | with `:inprocess`, the directories of the framework and its packages |
| `config.cybertrain.test_clock` | `false` (`true` once tests start the server) | send a moved `Time.now` as `X-Cybertrain-Test-Time` |
| `Cybertrain::Rails::TestHelper.cleanup` | `:deletion` | after each test that used the server; `:transaction`: rolled back, in process only; `nil`: none (see "Cleaning up") |
| `Cybertrain::Rails::TestHelper.keep_tables` | `[]` | tables the cleanup leaves as they are |

## What the proxy does

- Sends the method, path, query string, headers and body; drops hop-by-hop
  headers; adds `X-Forwarded-For`, `-Host`, `-Proto` and Rails' request id as
  `X-Request-Id`. The server it starts gets `CYBERTRAIN_TRUSTED_PROXY=1`, so
  `request.client_ip` is the browser's address.
- Passes the response through unchanged, compressed bodies and every
  `Set-Cookie` included, and streams it chunk by chunk, so Server-Sent
  Events and Turbo Streams over SSE work. On an `etag: true` route a small
  body of known length is read whole first, so Rails adds the `ETag` and
  answers the 304 ("The headers Rails adds").
- Relays WebSocket connections ("WebSocket"). Any other `Upgrade` header is
  dropped.
- Adds Rails' `config.action_dispatch.default_headers` the server did not
  send itself.
- Answers 502 when nothing listens on the port, 503 when a server it started
  does not answer within `boot_timeout` (inside Rails, by raising
  `BadGateway` or `Unavailable`; see "Development"), or what
  `config.cybertrain.on_unreachable` returns.
- Drops a browser's `X-Cybertrain-Rails-Session`; sends the session values
  `config.cybertrain.forward_session` names in it, signed ("Signed-in
  users").
- Drops a browser's `X-Cybertrain-Test-Time`; sends Rails' moved clock in
  it in tests ("RSpec").
- Keeps Zeitwerk out of `app/ctrain`: its Ruby is cybertrain's, not Rails'.

## Not in this version

- WebSocket over HTTP/2 between the browser (or front proxy) and Rails.
- Writing to Rails' session from cybertrain: it reads the values Rails
  forwards ("Signed-in users").
- Several cybertrain applications in one Rails application.

## Tests

```sh
bundle install
bundle exec rake test
```

The gems they need are in the `Gemfile`. They use a stand-in server and a
stand-in `cybertrain` command, not Spinel. The `RailsSession` concern
the generator writes runs there under CRuby, on what the proxy signed; after
changing it, also build a cybertrain application that includes it.

The tests of `spec_mode = :inprocess` run a real cybertrain application
(`test/in_process_test.rb`, `test/in_process_gate_test.rb`,
`test/rspec_inprocess_test.rb`) and are skipped unless `CYBERTRAIN_LOAD_PATH`
names the framework, its packages and those its `examples/blog` uses
(`script/spin_package_path.rb NAME` in the framework prints each one's directory):

```sh
CYBERTRAIN_LOAD_PATH=/src/CyberTrain:/src/spinel-http:/src/spinel-mysql:/src/spinel-telemetry:\
/src/cybertrain-hotwire:/src/cybertrain-agent:/src/cybertrain-authentication \
  bundle exec rake test
```

CI checks the framework out at the commit named at the top of
`.github/workflows/test.yml`, so none is skipped there, and runs
[examples/migrated](examples/migrated): its specs on Rails' code, in process
and through the compiled server, and `bin/mutations`, which breaks
`app/ctrain` a line at a time and expects them to fail. To run it here, put
the framework in `vendor/cybertrain` (git-ignored):

```sh
git clone https://github.com/saeki-mototsune/CyberTrain vendor/cybertrain
cd examples/migrated
bundle install
bundle exec rspec        # with CYBERTRAIN_LOAD_PATH, or the cybertrain command
```
