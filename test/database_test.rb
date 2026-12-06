require_relative "test_helper"
require "tmpdir"

class DatabaseTest < Minitest::Test
  Database = Cybertrain::Rails::Database

  def test_sqlite_gets_the_absolute_path_of_rails_file
    env = Database.env_for({ "adapter" => "sqlite3", "database" => "storage/development.sqlite3" }, root: "/srv/app")
    assert_equal({ "CYBERTRAIN_DATABASE" => "/srv/app/storage/development.sqlite3" }, env)

    env = Database.env_for({ adapter: "sqlite3", database: "/data/shop.sqlite3" }, root: "/srv/app")
    assert_equal "/data/shop.sqlite3", env["CYBERTRAIN_DATABASE"]
  end

  def test_sqlite_without_a_file_is_refused
    [":memory:", "file:x.db?mode=memory", ""].each do |database|
      error = assert_raises(Cybertrain::Rails::Error) do
        Database.env_for({ adapter: "sqlite3", database: database }, root: "/srv/app")
      end
      assert_match(/database file only/, error.message)
    end
  end

  def test_mysql_gets_a_mysql_url
    env = Database.env_for({ adapter: "mysql2", host: "127.0.0.1", port: 3307, username: "app",
                             password: "p@ss:w/rd", database: "shop_development" }, root: "/srv/app")
    assert_equal({ "DATABASE_URL" => "mysql://app:p%40ss%3Aw%2Frd@127.0.0.1:3307/shop_development?ssl_mode=disabled" },
                 env)
  end

  def test_mysql_defaults_and_timeouts
    url = Database.mysql_url(adapter: "trilogy", username: "root", database: "shop",
                             connect_timeout: 3, read_timeout: "20")
    assert_equal "mysql://root@127.0.0.1:3306/shop?ssl_mode=disabled&connect_timeout=3&read_timeout=20", url
  end

  def test_mysql_ssl_mode
    remote = { adapter: "mysql2", host: "db.example.com", username: "app", database: "shop" }
    assert_match(/ssl_mode=verify\z/, Database.mysql_url(remote))
    assert_match(/ssl_mode=verify\z/, Database.mysql_url(remote.merge(ssl_mode: "REQUIRED")))
    assert_match(/ssl_mode=verify\z/, Database.mysql_url(remote.merge(ssl_mode: :verify_identity)))
    error = assert_raises(Cybertrain::Rails::Error) { Database.mysql_url(remote.merge(ssl_mode: "DISABLED")) }
    assert_match(/without TLS only/, error.message)

    private_host = remote.merge(host: "10.1.2.3")
    assert_match(/ssl_mode=disabled\z/, Database.mysql_url(private_host))
    assert_match(/ssl_mode=disabled\z/, Database.mysql_url(private_host.merge(ssl_mode: "disabled")))
    assert_match(/ssl_mode=verify\z/, Database.mysql_url(private_host.merge(ssl_mode: "VERIFY_IDENTITY")))
    assert_match(/ssl_mode=disabled\z/, Database.mysql_url(remote.merge(host: "localhost")))
    assert_match(%r{@\[::1\]:3306/}, Database.mysql_url(remote.merge(host: "::1")))
  end

  def test_mysql_through_a_socket_is_refused
    error = assert_raises(Cybertrain::Rails::Error) do
      Database.mysql_url(adapter: "mysql2", socket: "/tmp/mysql.sock", database: "shop")
    end
    assert_match(/over TCP only/, error.message)
  end

  def test_other_adapters_are_refused
    error = assert_raises(Cybertrain::Rails::Error) do
      Database.env_for({ adapter: "postgresql", database: "shop" }, root: "/srv/app")
    end
    assert_match(/postgresql adapter/, error.message)
    assert_match(/SQLite \(sqlite3\) and MySQL 8.0/, error.message)
  end

  def test_the_application_must_be_built_for_the_same_database
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "bin"))
      assert_nil Database.application_kind(dir, "shop")

      File.write(File.join(dir, "bin/shop.rb"), "require \"cybertrain\"\nrequire_relative \"../gen/app\"\n")
      assert_equal :sqlite, Database.application_kind(dir, "shop")
      Database.check_application!(:sqlite, dir, "shop")
      error = assert_raises(Cybertrain::Rails::Error) { Database.check_application!(:mysql, dir, "shop") }
      assert_match(%r{require "cybertrain/mysql" in bin/shop.rb}, error.message)

      File.write(File.join(dir, "bin/shop.rb"), "require \"cybertrain/core/mysql\"\n")
      assert_equal :mysql, Database.application_kind(dir, "shop")
      Database.check_application!(:mysql, dir, "shop")
      assert_raises(Cybertrain::Rails::Error) { Database.check_application!(:sqlite, dir, "shop") }
    end
  end

  def test_configuration_database_names
    config = Cybertrain::Rails::Configuration.new
    assert_nil config.database_name
    assert_equal({}, config.database_env)
    config.database = true
    assert_equal "primary", config.database_name
    config.database = :animals
    assert_equal "animals", config.database_name
  end
end
