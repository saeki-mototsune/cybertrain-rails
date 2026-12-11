require_relative "test_helper"
require "open3"
require "tmpdir"
require "sqlite3"

# Runs the spec suite in test/fixtures/rails_app/spec with rspec-rails, in
# a child process, against a stand-in `cybertrain server` that reads the
# same SQLite database on a connection of its own (what the examples
# expect is written in them).
class RSpecTest < Minitest::Test
  APP = File.expand_path("fixtures/rails_app", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "test.sqlite3")
    @cli = File.join(@dir, "fake-cybertrain")
    File.write(@cli, "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, @cli)
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def rspec(*paths, env: {})
    variables = { "FAKE_CLI" => @cli, "DB_PATH" => @db, "FAKE_SERVER" => File.join(APP, "spec/support/fake_server.rb"),
                  "CYBERTRAIN_ROUTES" => nil, "CTRAIN_TEST_PORT" => nil }.merge(env)
    command = [RbConfig.ruby, "-I", LIB, Gem.bin_path("rspec-core", "rspec"), "--no-color", *paths]
    out, status = Open3.capture2e(variables, *command, chdir: APP)
    [out, status]
  end

  def query(sql)
    db = SQLite3::Database.new(@db)
    db.execute(sql)
  ensure
    db&.close
  end

  def titles
    query("SELECT title FROM articles ORDER BY id").flatten
  end

  def test_tagged_examples_commit_and_clean_up_untagged_ones_roll_back
    out, status = rspec("spec/requests/articles_spec.rb", "spec/requests/plain_spec.rb", "spec/system/articles_spec.rb")
    assert status.success?, out
    assert_match(/10 examples, 0 failures/, out)
    # The untagged examples' rows were rolled back; the last example,
    # tagged, left nothing behind, not even the fixture; the table named
    # in keep_tables kept its row.
    assert_equal [], titles
    assert_equal [["kept"]], query("SELECT name FROM categories")
  end

  # A file run on its own does not depend on another file having started
  # the server.
  def test_a_spec_file_runs_alone
    out, status = rspec("spec/requests/plain_spec.rb")
    assert status.success?, out
    assert_match(/4 examples, 0 failures/, out)
  end

  def test_routes_off_leave_the_tag_without_effect
    out, status = rspec("spec/off", env: { "CYBERTRAIN_ROUTES" => "off" })
    assert status.success?, out
    assert_match(/2 examples, 0 failures/, out)
    assert_equal ["from a fixture"], titles
  end
end
