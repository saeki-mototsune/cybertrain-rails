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

Status: first version (0.1.0), not released to rubygems.org. Use it from
GitHub: `gem "cybertrain-rails", github: "saeki-mototsune/cybertrain-rails"`.
The design record is D118 in [CyberTrain's docs/design.md](https://github.com/saeki-mototsune/CyberTrain/blob/main/docs/design.md).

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

The path is forwarded as Rails received it: `/articles/1` reaches the
cybertrain application as `/articles/1`, so its `config/routes.rb` uses the
same paths (`resources :articles`). cybertrain has no mount point, so with
`strip_prefix: true` the links it writes lack the prefix; use that for APIs,
not for pages.

## Development

`bin/rails server` is all there is to run. The first request to a
cybertrain route starts `cybertrain server 3100` in `app/ctrain` (the CRuby
preview answers at once, the compiled binary takes the port when its build
finishes) and the proxy waits for it, up to `boot_timeout`. The server is
stopped when Rails exits. `rails console` and rake tasks never start it.
If a cybertrain server is already listening on the port (you started it
yourself to watch its output), that one is used.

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

`config.cybertrain.build_on_precompile = true` makes `assets:precompile`
build the binary too (the machine that precompiles then needs Spinel).
The binary reads its own settings from the environment
(`CYBERTRAIN_SECRET_KEY_BASE` and the rest, see cybertrain's configuration
guide); `config.cybertrain.env` adds variables to what `ctrain:server` and a
development server get.

## Rake tasks

| Task | Runs, in app/ctrain |
| --- | --- |
| `ctrain:build` | `cybertrain build` |
| `ctrain:server` | `dist/NAME server` (`cybertrain server PORT` in development), in the foreground |
| `ctrain:migrate` | `dist/NAME migrate`, or `cybertrain db migrate` in development or before a build |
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
| `config.cybertrain.env` | `{}` | extra environment for the server |
| `config.cybertrain.allowed_hosts` | the plain names in `config.hosts` | passed as `CYBERTRAIN_ALLOWED_HOSTS` |
| `config.cybertrain.preserve_host` | `true` | send the browser's `Host` upstream (else `host:port`) |
| `config.cybertrain.open_timeout` / `read_timeout` / `boot_timeout` | `5` / `60` / `120` | seconds |
| `config.cybertrain.build_on_precompile` | `false` | `assets:precompile` runs `ctrain:build` |

## What the proxy does

- Sends the method, path, query string, headers and body; drops hop-by-hop
  headers; adds `X-Forwarded-For`, `-Host`, `-Proto` and Rails' request id as
  `X-Request-Id`. The server it starts gets `CYBERTRAIN_TRUSTED_PROXY=1`, so
  `request.client_ip` is the browser's address.
- Passes the response through unchanged, compressed bodies and every
  `Set-Cookie` included, and streams it chunk by chunk, so Server-Sent
  Events and Turbo Streams over SSE work.
- Answers 502 when nothing listens on the port, 503 when a server it started
  does not answer within `boot_timeout`.
- Keeps Zeitwerk out of `app/ctrain`: its Ruby is cybertrain's, not Rails'.

## Not in this version

- WebSocket (the proxy does not hijack the connection); use SSE, or route
  `/cable`-style paths to the cybertrain port in your front proxy.
- Sharing the Rails session or the signed-in user with cybertrain: the two
  applications have their own cookies and secrets.
- Several cybertrain applications in one Rails application.

## Tests

```sh
bundle install
bundle exec rake test
```

They need `railties`, `actionpack`, `rack` and `webrick`, and use a stand-in
server, not Spinel.
