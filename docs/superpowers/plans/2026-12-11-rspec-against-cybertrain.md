# Plan: run a Rails app's existing RSpec against its cybertrain rewrite

Spec: docs/superpowers/specs/2026-12-11-rspec-against-cybertrain-design.md (agreed 2026-12-11).

Two repositories, two branches named `claude/project-thread-x1lj7y`:
CyberTrain (`/home/claude/CyberTrain`) and cybertrain-rails
(`/home/claude/cybertrain-rails`). Each repository's work is one implementer,
run one after the other in the same repository; the two repositories may run
in parallel (separate trees).

## A. CyberTrain (framework PR, own branch, own PR)

### A1. The test environment's server has forgery protection off by default
- Files: `cybertrain/application.rb` (boot: in the test environment,
  `c.csrf_unless_given(false)` before the stack is built), the doc comment of
  `Config#csrf` in `cybertrain/config.rb`, `docs/guide/testing.md` (and the
  translations the docs checks require), `docs/design.md` (a new D-number).
- Rule: an application booted with CYBERTRAIN_ENV=test (any role that serves
  requests: `cybertrain server`, the built binary's `server`) leaves CSRF off
  unless config/app.rb assigned `csrf`, as `cybertrain test` does and as
  Rails' test environment does. Development and production unchanged.
- Verify: a test program under `test/` (snapshot `.expected`) that boots an
  Application with env test and asserts a POST without a token passes, and
  with `c.csrf = true` assigned gets 403; run it compiled with `spin test
  test/<file>.rb`, plus the existing CSRF test programs.

### A2. An outside test driver can set the clock per request
- Files: a new middleware `cybertrain/middleware/test_clock.rb`, wired in
  `Application#build_stack` outermost (outside RequestId, so log lines follow
  the clock); `cybertrain/config.rb` reads `CYBERTRAIN_TEST_CLOCK`
  (`Config.flag_text?`) into `test_clock`; `validation_error` refuses it
  outside the test environment (a boot error, not silently ignored).
- Behaviour: when on, a request carrying `X-Cybertrain-Test-Time: <integer
  epoch seconds>` runs inside `Clock.travel_during(Time.at(n).utc)`; a
  missing or malformed header runs at whatever the clock is. Documented as
  a test-only, one-request-at-a-time device (the clock is process-wide).
- Docs: testing guide section "Driving the server from another test suite"
  (the CSRF default and this header), `docs/guide/configuration.md`
  variable list, design.md entry, translations as the checks require.
- Verify: test program asserting `Time.current` inside a controller follows
  the header, ignores a bad value, and that boot refuses the variable
  outside test; compiled with `spin test`.
- Gate: `script/gate` must pass; run the touched test programs compiled.

## B. cybertrain-rails (gem PR)

### B1. Database cleanup after a test that used the server
- Files: `lib/cybertrain/rails/test_help.rb`.
- `TestHelper.cleanup` (`:deletion` default, `nil` off), `TestHelper.keep_tables`
  (extra names). `TestHelper.clean_database!` deletes every row of every table
  of ActiveRecord::Base's connection except `schema_migrations`,
  `ar_internal_metadata`, `cybertrain_*` and keep_tables, inside
  `disable_referential_integrity`. Minitest: a `teardown` in the `included` block.
- Verify: test in `test/test_help_test.rb` against SQLite.

### B2. RSpec entry point
- Files: new `lib/cybertrain/rails/rspec.rb`.
- `require "cybertrain/rails/rspec"` (after rspec-rails) configures: groups with
  `cybertrain: true` metadata get `use_transactional_tests = false`, `before`
  start_server, `after` clean_database!. Works for request, system and feature
  specs. No effect when the routes are switched off (B3).
- Verify: a fixture spec suite run in a subprocess with rspec-rails against the
  stand-in upstream: a record created with `Model.create!` in the example is seen
  by the server (committed), is gone after the example, and a later example
  without the tag still runs in a transaction. Add rspec-rails to the Gemfile.

### B3. Switch the cybertrain routes off: `CYBERTRAIN_ROUTES=off`
- Files: `configuration.rb` (`routes_enabled`, from `CYBERTRAIN_ROUTES`:
  `off`/`0`/`false` turn it off), `proxy.rb` (when off: `[404, {"x-cascade" =>
  "pass"}, []]` before anything else, so the Rails route drawn after answers),
  `test_help.rb` (start_server does nothing when off), `rspec.rb` (tag has no
  effect when off: transactions stay on).
- Verify: proxy test + routing test (a later Rails route answers when off).

### B4. Forward the test clock
- Files: `test_help.rb` (start_server adds `CYBERTRAIN_TEST_CLOCK=1` to the
  server env), `configuration.rb` (`test_clock`, set by start_server),
  `proxy.rb` (when `test_clock` and `Time.now` is ≥1s from
  `Process.clock_gettime(Process::CLOCK_REALTIME)`, send
  `X-Cybertrain-Test-Time: Time.now.to_i`; never forward a browser-sent one).
- Verify: proxy test with `travel_to` (ActiveSupport::Testing::TimeHelpers).

### B5. Docs
- README: "Testing through Rails" gets an RSpec part (rails_helper, tagging
  existing files with `define_derived_metadata`, cleanup, `CYBERTRAIN_ROUTES=off`
  comparison runs, the test clock, what cannot pass: assigns/render_template,
  Rails session, mail/job matchers for cybertrain's side). Configuration table.
- Verify: `bundle exec rake test` passes.
