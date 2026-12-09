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
