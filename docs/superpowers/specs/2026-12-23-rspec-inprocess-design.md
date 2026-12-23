# Existing RSpec specs against CyberTrain code, in process

Status: agreed with Saeki on 2026-12-23 ("OK それで進めて"). The changes marked
"checked first" came out of the checks made before the implementation, those
marked "as built" out of the implementation.

## Why

A team moves the controllers, models and views of a Rails application to a
CyberTrain application (app/ctrain) and wants the RSpec suite it already has
(request, controller, model, system) to test the moved code, with the edit and
run loop RSpec gives: no compile, stubs, FactoryBot, `travel_to`.

Server mode (`cybertrain: true` today) runs the compiled test server: it can
serve request and system specs only, and a model spec has nothing to call.

## What

- `config.cybertrain.spec_mode = :inprocess` in config/environments/test.rb:
  the CyberTrain application is loaded under CRuby inside the rspec process,
  beside Rails. Without it nothing changes (server mode).
- `CYBERTRAIN_SPEC=server` (or `inprocess`) overrides the setting: CI runs
  request and system specs against the compiled server too.
  `CYBERTRAIN_ROUTES=off` still means the old Rails code, and wins over both.
- Checked first: the mode is a Rails setting, not a line of rails_helper.
  Zeitwerk must be told to ignore a leftover Rails file of a moved class
  before it sets up its autoloads (ignoring one later breaks on a reload, and
  is too late under `config.eager_load`, which generated test.rb files turn on
  in CI).
- As built: the setting is read after config/initializers, in the test
  environment only and with the cybertrain routes on. The step that ignores
  the leftovers is among Rails' last initializers (its Finisher), before the
  autoloader is set up: as one of the railtie's or the application's own it
  moved other initializers, or was moved by them.

### Isolation

- CyberTrain's files (framework, spinel-* packages, application) are compiled
  through a `RubyVM::InstructionSequence.load_iseq` hook that rewrites the
  source with Prism, same line numbers: top-level constants Rails or a gem
  also defines get a `Cybertrain` prefix (`I18n` -> `CybertrainI18n`), and
  each file gets `using` of a refinement holding the framework's extensions of
  Integer, Time, Date and BigDecimal. The core classes keep Rails' methods.
- Always renamed: I18n, ActiveSupport, ActionMailer, ActionDispatch,
  ViewComponent, ApplicationController, ApplicationHelpers, ApplicationHelper,
  ApplicationRecord, ApplicationJob, ApplicationMailer. The application adds
  its own with `config.cybertrain.spec_keep_rails = %w[Current]`: the Rails
  class keeps the name. As built: a group that describes such a class tests
  Rails', and is named on stderr.
- Every other class of app/ctrain keeps its name. Rails files that define the
  same constant are ignored by Zeitwerk and listed once at boot.
- bootsnap keeps working for Rails' files (checked first).

### Database

- Shared (`config.cybertrain.database`): CyberTrain connects to Rails' test
  database as it is; nothing is deleted or migrated.
- Own: CyberTrain's test database is made afresh, as `cybertrain test` does.
- Rails and CyberTrain hold separate connections, so cleanup is by deletion
  (both databases). `TestHelper.cleanup = :transaction` is an opt-in for specs
  that touch CyberTrain's models only: each example runs in
  `Cybertrain::DB.begin_test_transaction`.
- SQLite and MySQL 8.0 (both checked first).
- As built, for a SQLite file both sides share: Rails' sqlite3 gem carries an
  SQLite library of its own, and two libraries in one process undo each
  other's file locks, which lost rows and damaged the file. A gate
  (`in_process/gate.rb`) lets one side in at a time, the other waiting; a
  wait for an open transaction ends in an error after 4 seconds, any other
  after 30. One connection is kept open, so that Rails closing its last one
  does not delete the write-ahead log.

### Specs

- request: the proxy calls the application in the process instead of HTTP.
- system/feature: rack_test and real browsers, through the same proxy.
- model: the CyberTrain class itself, FactoryBot and shoulda included.
- controller: `described_class < Cybertrain::Controller` gets an example group
  of its own: `get :show, params:, session:`, `response`, `assigns`,
  `controller`, `render_template`, `redirect_to`.
- helper (as built): `helper` is the object the application's views have, not
  Action View's.
- view, routing (as built): they test Rails' own files, so they are left out
  while the routes are on (`filter_run_excluding type:`), as is any example
  that only Rails can pass (`full_description:`), without a change to a spec
  file. One that asks for a controller that moved is an error that says so.
- `travel_to`, `freeze_time`, `travel_back` move `Cybertrain::Clock` too.
- `have_enqueued_mail`-style checks: ActionMailer::Base.deliveries receives
  what CyberTrain delivers in tests. `have_enqueued_job` works for
  CyberTrain's jobs by name.
- SSE and WebSocket routes raise an error that names CYBERTRAIN_SPEC=server.

### Compatibility for spec code only

`raise_error(ActiveRecord::RecordNotFound / RecordInvalid)`,
`errors.added? / of_kind? / messages`, `Relation == Array`, `validators_on`,
`reflect_on_association` exist for specs. Called from a file of the CyberTrain
application they raise NoMethodError: the compiled program has none of them,
and a spec must not pass on code that will not compile.

## Not done

Compiling specs; a proxy object per model over HTTP; Ruby::Box (experimental);
a process without Rails (FactoryBot alone loads the real I18n).
A pass in process is not acceptance of the compiled program: CI keeps a
`CYBERTRAIN_SPEC=server` run and `cybertrain build`.
