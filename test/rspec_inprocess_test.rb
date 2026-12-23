require_relative "test_helper"
require_relative "in_process_app"
require "open3"
require "sqlite3"
require "tmpdir"

# An application's specs, run by rspec-rails on the cybertrain code loaded in
# the rspec process (config.cybertrain.spec_mode = :inprocess): the suite of
# test/fixtures/rspec_inprocess/spec, where what the examples expect is
# written. Needs the framework, as test/in_process_test.rb does, and is
# skipped without it.
class RSpecInProcessTest < Minitest::Test
  App = CybertrainRailsTest::InProcessApp
  LIB = File.expand_path("../lib", __dir__)

  def self.app
    @app ||= begin
      dir = Dir.mktmpdir("cybertrain-rails-rspec")
      Minitest.after_run { FileUtils.rm_rf(dir) }
      App.build_with_specs(File.join(File.realpath(dir), "app"))
    end
  end

  def setup
    skip App::MISSING unless App::FRAMEWORK
  end

  def rspec(*paths, env: {}, app: self.class.app)
    Open3.capture2e(environment(env), *command(*paths), chdir: app)
  end

  def command(*paths)
    [RbConfig.ruby, "-I", LIB, Gem.bin_path("rspec-core", "rspec"), "--no-color", *paths.map { |path| "spec/#{path}" }]
  end

  def environment(env)
    { "RAILS_ENV" => "test", "CYBERTRAIN_SPEC" => nil, "CYBERTRAIN_ROUTES" => nil, "CYBERTRAIN_ENV" => nil,
      "DATABASE_URL" => nil, "TEST_ENV_NUMBER" => nil }.merge(env)
  end

  def assert_specs(count, *paths, **)
    out, status = rspec(*paths, **)
    assert status.success?, out
    assert_match(/^#{count || '\d+'} examples?, 0 failures$/, out)
    out
  end

  # A scratch database shared by Rails and cybertrain.
  def shared
    Dir.mktmpdir { |dir| yield({ "SHARE_DB" => "1", "DB_PATH" => File.join(dir, "rails_test.sqlite3") }) }
  end

  def count(path, table)
    db = SQLite3::Database.new(path)
    db.get_first_value("SELECT COUNT(*) FROM #{table}")
  ensure
    db&.close
  end

  def own_count(table) = count(File.join(self.class.app, "app/ctrain/storage/test.sqlite3"), table)

  def test_model_specs
    assert_specs(8, "models/article_spec.rb")
    assert_equal 0, own_count("articles")
  end

  def test_compatibility_is_for_specs_alone
    assert_specs(23, "models/compatibility_spec.rb")
  end

  def test_shoulda_matchers_pass_and_refuse
    assert_specs(41, "models/shoulda_spec.rb")
  end

  def test_factory_bot
    assert_specs(3, "models/factories_spec.rb")
  end

  def test_model_specs_on_the_database_of_rails
    shared do |env|
      assert_specs(nil, "models", "isolation", env: env)
      assert_equal 0, count(env["DB_PATH"], "articles")
    end
  end

  def test_controller_specs
    assert_specs(22, "controllers/notices_controller_spec.rb", "controllers/rails_controller_spec.rb")
    # With rails-controller-testing, whose assigns is for Action Controller's.
    assert_specs(22, "controllers/notices_controller_spec.rb", "controllers/rails_controller_spec.rb",
                 env: { "CONTROLLER_TESTING" => "1" })
  end

  def test_controller_specs_check_the_csrf_token_when_it_is_on
    assert_specs(1, "controllers/csrf_spec.rb", env: { "CSRF" => "1" })
  end

  def test_helper_specs_have_what_a_view_of_the_application_has
    assert_specs(5, "helpers")
  end

  def test_a_group_of_a_class_that_stays_rails_is_named
    out = assert_specs(7, "kept", env: { "KEEP" => "Authentication ArticlesController" })
    named = out.scan(/\[cybertrain\] (\S+) describes Rails' (\w+), not the cybertrain application's, which is (\w+) here/)
    assert_equal [
      ["./spec/kept/application_helper_spec.rb:4", "ApplicationHelper", "CybertrainApplicationHelper"],
      ["./spec/kept/controller_spec.rb:4", "ArticlesController", "CybertrainArticlesController"]
    ], named, out
    refute_match(/describes Rails'/, assert_specs(nil, "helpers", "controllers/rails_controller_spec.rb"))
  end

  def test_request_specs
    assert_specs(6, "requests")
  end

  def test_system_specs
    assert_specs(1, "system")
  end

  def test_view_and_routing_specs_of_what_moved_say_to_leave_them_out
    out, status = rspec("rails_own")
    refute status.success?
    assert_match(/^3 examples, 2 failures$/, out)
    assert_match(/a view spec tests Rails' own views, and ArticlesController is the cybertrain application's/, out)
    assert_match(/a routing spec tests Rails' own routes, and .*CYBERTRAIN_ROUTES=off/, out)
    refute_match(/name ArticlesController in/, out)
  end

  def test_jobs_and_mail
    assert_specs(33, "mail_and_jobs")
  end

  def test_an_example_leaves_nothing_to_the_next
    assert_specs(9, "isolation")
  end

  def test_nor_does_one_that_raises
    out, status = rspec("failing")
    refute status.success?
    assert_match(/^3 examples, 2 failures$/, out)
    assert_match(/half-way/, out)
    refute_match(/starts clean/, out)
    shared do |env|
      out, = rspec("failing", env: env)
      assert_match(/^3 examples, 2 failures$/, out)
      refute_match(/starts clean/, out)
    end
  end

  def test_an_untagged_example_that_wrote_is_cleaned_up_after_and_the_first_is_named
    out = assert_specs(8, "untagged/untagged_spec.rb")
    assert_equal ["[cybertrain] ./spec/untagged/untagged_spec.rb:9 wrote through the cybertrain application"],
                 out.scan(/\[cybertrain\] \S+ wrote through the cybertrain application/)
    assert_equal 0, own_count("articles")
    shared do |env|
      out = assert_specs(34, "untagged", env: env)
      assert_equal 1, out.scan("wrote through").size, out
      assert_equal 0, count(env["DB_PATH"], "articles")
    end
  end

  def test_rows_of_a_before_all_hook_are_deleted_and_the_first_group_is_named
    named = /\[cybertrain\] (.+) \(\S+:\d+\) created rows of (\w+) in before\(:all\)/
    out = assert_specs(5, "context_rows/lost_spec.rb")
    assert_equal [["Product with rows of before(:all)", "products"]], out.scan(named), out
    assert_match(/before\(:each\).*TestHelper\.keep_tables/, out)
    out = assert_specs(8, "context_rows/kept_spec.rb")
    refute_match(/created rows|without the tag/, out)
    shared do |env|
      out = assert_specs(3, "context_rows/rails_rows_spec.rb", env: env)
      assert_equal [["Rails' rows of before(:all)", "notes"]], out.scan(named), out
    end
    shared do |env|
      assert_specs(13, "context_rows/lost_spec.rb", "context_rows/kept_spec.rb", env: env)
    end
  end

  def test_cleanup_in_a_transaction
    env = { "CLEANUP" => "transaction" }
    assert_specs(8, "transaction", env: env)
    assert_specs(nil, "models", "isolation", "mail_and_jobs", "controllers/notices_controller_spec.rb", "requests", env: env)
    shared { |database| assert_specs(5, "transaction", env: env.merge(database)) }
  end

  # The same files against the compiled server: nothing of this is loaded.
  def test_server_mode_and_routes_off_keep_the_specs_as_they_were
    probe = 'at_exit { puts "loaded: #{$LOADED_FEATURES.grep(%r{/cybertrain/(preview|rails/rspec/)}).size}" }'
    { "CYBERTRAIN_SPEC" => "server", "CYBERTRAIN_ROUTES" => "off" }.each do |name, value|
      out, status = Open3.capture2e(environment(name => value), RbConfig.ruby, "-I", LIB, "-e", <<~RUBY, chdir: self.class.app)
        #{probe}
        $LOAD_PATH.unshift "spec"
        require "rspec/core"
        require "rails_helper"
      RUBY
      assert status.success?, out
      assert_match(/loaded: 0/, out)
    end
  end

  # parallel_tests: TEST_ENV_NUMBER, "" for the first.
  def test_two_processes_at_once
    outs = ["", "2"].map do |number|
      Thread.new { rspec("models/article_spec.rb", "isolation", env: { "TEST_ENV_NUMBER" => number }) }
    end.map(&:value)
    outs.each { |out, status| assert status.success?, out }
  end
end
