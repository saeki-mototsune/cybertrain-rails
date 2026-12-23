# RSpec in process Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run a Rails application's existing RSpec suite on the code it moved to CyberTrain, inside the rspec process.

**Architecture:** CyberTrain gains a CRuby-only loader (`cybertrain/preview/embedded.rb`) that loads and boots an application beside Rails without touching Rails' constants or core classes. cybertrain-rails uses it when `config.cybertrain.spec_mode` is `:inprocess`: the proxy dispatches in process, and an RSpec layer adds controller groups, cleanup, clock and compatibility for spec code.

**Tech Stack:** Ruby 3.2+, Prism, RubyVM::InstructionSequence, Rails 7.1+, rspec-rails, FactoryBot, shoulda-matchers.

**Spec:** docs/superpowers/specs/2026-12-23-rspec-inprocess-design.md. A throwaway spike that passes 33 of 35 specs is in /tmp/spike (s1/world.rb, s2/spec/*.rb): read it for the mechanics, do not copy its style.

## Global Constraints

- CyberTrain: branch `claude/project-thread-6qjmh2`; framework lines at most 120 characters; `script/gate` passes on every commit; code only CRuby runs lives under `cybertrain/preview/` and nothing compiled requires it.
- cybertrain-rails: branch `claude/project-thread-6qjmh2`; server mode and `bundle exec rake test` unchanged; no new runtime dependency (`prism` is a default gem from Ruby 3.3; on 3.2 raise a LoadError that says `gem "prism"`).
- Renamed constants get the prefix `Cybertrain` (`CybertrainI18n`).
- Author of commits: `saeki-mototsune <78299121+saeki-mototsune@users.noreply.github.com>`, trailers as in the repository's latest commits given by the coordinator. No push.
- English comments and docs in the style of the neighbouring files; docs/design.md describes the present only.

## Review Focus

- A spec run from Rails.root with relative paths: `File.read("spec/fixtures/x")` still works and `Dir.pwd` is unchanged after boot, while CyberTrain finds its views, public files and uploads. (Task 1)
- A leftover `app/models/article.rb` with `config.eager_load = true`: the CyberTrain class is the one specs see, no superclass mismatch. (Task 3)
- An example that raises half-way, or a `travel_to` never undone: the next example starts with a clean database and the real time. (Task 4)
- Rails' own code after boot: `1.day`, `Time.zone.now`, `Time.current`, `I18n.t`, `number.to_s` behave as before. (Task 1 and 3)
- Application code that calls a compatibility method (`errors.added?` in app/ctrain): NoMethodError, not a pass. (Task 4)

---

### Task 1: CyberTrain: `Cybertrain::Preview::Embedded`

**Files:**
- Create: `cybertrain/preview/embedded.rb` (load, boot, cleanup), `cybertrain/preview/embedded/source.rb` (Prism rewrite), `cybertrain/preview/embedded/core_extensions.rb` (snapshot, restore, refine)
- Modify: `cybertrain/test/bundle/common.rb` (extract the settings part of `Bundle.boot` as `Bundle.test_settings!`, same behaviour), `docs/design.md` (D227), `docs/guide/testing.md` if it names the preview
- Test: `test/cruby/preview_embedded.rb` + `.expected`

**Interfaces (Produces, all on `Cybertrain::Preview::Embedded`):**
- `ALWAYS_RENAMED : Array<Symbol>` (the spec's eleven names)
- `load(root:, packages: $LOAD_PATH-independent Array<String>, env: Hash = {}, rename: Array<String|Symbol> = [], adapter: :sqlite | :mysql) -> nil`: puts `packages` (the framework's and spinel-* directories) first on $LOAD_PATH, installs the hook, applies `env` to ENV only while loading, loads framework, config/app, gen/app, gen/migrations. Second call with the same root is a no-op, with another root raises ArgumentError. Raises when another `load_iseq` hides the hook.
- `boot(database: :own | :shared) -> Cybertrain::Application`: `:own` = `Bundle.boot`; `:shared` = `Bundle.test_settings!`, connect, no delete, no migrate. Idempotent. Afterwards every configured path is absolute and Dir.pwd is what it was.
- `app`, `root`, `loaded?`, `renamed -> Hash{Symbol=>Symbol}`
- `application_file?(path) -> bool`: path is inside `root`
- `application_constants(root) -> Array<String>`: top-level classes and modules app/ctrain's app/, lib/ and gen/ files define, read with Prism without loading
- `clean_database!(keep: Array<String> = []) -> nil`: deletes every row of CyberTrain's database but `schema_migrations`, `ar_internal_metadata`, `cybertrain_*` and `keep`
- `gen_current?(root) -> bool` and `generate!(root)`: gen/ freshness and `bin/gen.rb` run in a child CRuby

- [ ] Write `test/cruby/preview_embedded.rb`: with stand-ins for Rails' `I18n`, `ActiveSupport`, `ApplicationController`, `Integer#day` and `Time.zone` defined first, load and boot a copy of examples/blog, then assert: stand-ins untouched; `CybertrainApplicationController < Cybertrain::Controller`; `ArticlesController.superclass` is it; GET /articles through `app.call` is 200 with the article's title; Dir.pwd and ENV unchanged; a backtrace line number of an application method equals the source line; `:shared` boot keeps an existing row; `clean_database!` empties `articles`.
- [ ] Run it, see it fail; implement; pass (`ruby -E UTF-8 -I. ... test/cruby/preview_embedded.rb`, `script/test-cruby` as CI runs it).
- [ ] `script/gate`; `spin test` for the two smallest tests that load test/bundle/common.rb; commit.

### Task 2: CyberTrain: a writer for every `belongs_to`

**Files:**
- Modify: `cybertrain/generator/association_emitter.rb` (`belongs_to_writer(plan)`), `cybertrain/generator/models_emitter.rb:787`, `docs/design.md`, `docs/guide/associations.md` and its translations
- Regenerate: `examples/blog/gen`, `examples/chat/gen`, generated fixtures
- Test: the association tests' fixtures in `test/`, `examples/blog/test`

**Interfaces (Produces):** `comment.article = article`, `Comment.new(article: article)`, `Comment.create(article: ...)`. The key is stored and the record cached; nil gives NULL, or 0 in a NOT NULL key; an unsaved record gives 0 (no autosave, as the polymorphic writer); another class raises ArgumentError `article= takes Article (or nil)`. An application's own `def article=` wins as for other generated methods.

- [ ] Failing test, implement, regenerate, compiled tests of associations and the blog's `cybertrain test`, `script/gate`, commit.

### Task 3: cybertrain-rails: the mode, the transport, `.json`

**Files:**
- Create: `lib/cybertrain/rails/in_process.rb` (load path, load, boot, dispatch), `test/in_process_test.rb`
- Modify: `configuration.rb` (`spec_mode`, `spec_keep_rails`, `spec_load_path`), `railtie.rb`, `proxy.rb`, `test_help.rb`, `rspec.rb`, `routing.rb`

**Interfaces:**
- Consumes: Task 1.
- Produces: `config.cybertrain.spec_mode` (:server default, :inprocess; ENV CYBERTRAIN_SPEC wins; another value raises Error); `Cybertrain::Rails::InProcess.enabled?` (test env, mode inprocess, routes on), `.ignore_leftovers!(autoloaders) -> Array<String>`, `.load!`, `.boot!`, `.call(method, path, headers, body, remote_addr) -> [status, headers, body]`, `.after_test`.
- Load path: `spec_load_path` or ENV `CYBERTRAIN_LOAD_PATH` (File::PATH_SEPARATOR), else the `-I` directories of `config.cli spin flags` run in the application.
- Railtie: ignore leftovers before `:setup_main_autoloader`; `load!` in the first `to_prepare`, once.
- `cybertrain "/articles"` also answers `/articles.json` (any `/articles.EXT`), in every mode; `/articlesx` does not.

- [ ] Tests first for: mode parsing; leftovers ignored with eager_load on and off; request round trip (headers, cookies, body, redirect, HEAD, strip_prefix, forward_headers); SSE and WebSocket error; `.json` route; server mode unchanged. Commit.

### Task 4: cybertrain-rails: RSpec types and compatibility

**Files:**
- Create: `lib/cybertrain/rails/rspec/{controller_example_group,compatibility,time_travel,mail_and_jobs}.rb`
- Modify: `rspec.rb`; Test: `test/rspec_inprocess_test.rb` + specs in `test/fixtures/`

**Interfaces:** Consumes Task 3. In-process groups described by a Cybertrain::Model or Cybertrain::Controller are tagged `cybertrain: true` by themselves. An untagged example that wrote through CyberTrain is cleaned up too, with one warning per run. `TestHelper.cleanup = :transaction`.

- [ ] Specs first, one per line of the design's "Specs" and "Compatibility" sections, and the Review Focus lines; shoulda's presence, length, uniqueness, have_many, belong_to pass, or the README names the matcher that does not and why. Commit.

### Task 5: a migrated application, CI, README

**Files:**
- Create: `examples/migrated/` (rails new-style application with a scaffold of articles and comments, its generated and hand-written specs of each type, app/ctrain with the MVC moved, leftovers kept), `.github/workflows/test.yml` job `migrated-app`
- Modify: README.md ("RSpec", "Configuration")

- [ ] The same unedited spec files pass three ways: `CYBERTRAIN_ROUTES=off`, in process, `CYBERTRAIN_SPEC=server` (request and system only). CI runs the first two on every pull request and the third on Ruby 3.3 with Spinel installed.
- [ ] README: setting it up, what each spec type gets, what does not work, the three commands. Commit.
