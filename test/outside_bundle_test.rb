require_relative "test_helper"
require "open3"

# Cybertrain::Rails.outside_bundle: the environment of a child that runs
# the cybertrain CLI, which is installed beside the application's bundle.
class OutsideBundleTest < Minitest::Test
  PRINT = 'print [ENV["BUNDLE_GEMFILE"], ENV["RUBYOPT"].to_s.include?("bundler/setup"), ENV["EXTRA"]].inspect'.freeze

  def child(env)
    out, status = Open3.capture2e(env, RbConfig.ruby, "-e", PRINT)
    assert status.success?, out
    out
  end

  def test_a_child_of_a_bundled_process_gets_the_environment_bundler_found
    skip "needs a bundled process (bundle exec rake test)" if ENV["BUNDLE_GEMFILE"].to_s.empty?

    assert_match(/bundler\/setup/, ENV["RUBYOPT"].to_s)
    assert_equal '[nil, false, "x"]', child(Cybertrain::Rails.outside_bundle("EXTRA" => "x"))
    # The caller's own variables win over what is undone.
    assert_equal "-W0", Cybertrain::Rails.outside_bundle("RUBYOPT" => "-W0")["RUBYOPT"]
  end

  # Bundler.unbundled_env is the environment as it was when Bundler loaded:
  # only Bundler's variables are taken from it.
  def test_a_variable_set_after_bundler_loaded_reaches_the_child
    skip "needs a bundled process (bundle exec rake test)" if ENV["BUNDLE_GEMFILE"].to_s.empty?

    home = ENV["HOME"]
    ENV["EXTRA"] = "set in an initializer"
    ENV["HOME"] = "/changed/since"
    ENV["BUNDLE_SET_SINCE"] = "1"
    env = Cybertrain::Rails.outside_bundle
    refute env.key?("EXTRA")
    refute env.key?("HOME")
    refute env.key?("PATH")
    assert_nil env.fetch("BUNDLE_SET_SINCE")
    assert_equal '[nil, false, "set in an initializer"]', child(env)
    # config.cybertrain.env (the caller's variables) still wins.
    assert_equal '[nil, false, "x"]', child(Cybertrain::Rails.outside_bundle("EXTRA" => "x"))
  ensure
    ENV.delete("EXTRA")
    ENV.delete("BUNDLE_SET_SINCE")
    ENV["HOME"] = home
  end

  def test_env_is_returned_as_it_is_outside_a_bundle
    gemfile = ENV.delete("BUNDLE_GEMFILE")
    assert_equal({ "EXTRA" => "x" }, Cybertrain::Rails.outside_bundle("EXTRA" => "x"))
  ensure
    ENV["BUNDLE_GEMFILE"] = gemfile if gemfile
  end

  def test_a_bundle_that_holds_the_cli_is_kept
    skip "needs a bundled process (bundle exec rake test)" if ENV["BUNDLE_GEMFILE"].to_s.empty?

    Gem.loaded_specs["cybertrain"] = Gem::Specification.new("cybertrain", "0")
    assert_equal({}, Cybertrain::Rails.outside_bundle)
  ensure
    Gem.loaded_specs.delete("cybertrain")
  end
end
