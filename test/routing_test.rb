require_relative "test_helper"
require "action_controller"

class RoutingTest < Minitest::Test
  class PagesController < ActionController::Base
    def show
      render plain: "rails"
    end
  end

  def setup
    @upstream = CybertrainRailsTest::Upstream.new
    Cybertrain::Rails.reset!
    Cybertrain::Rails.config = CybertrainRailsTest.config_for(@upstream.port)
  end

  def teardown
    @upstream.shutdown
    Cybertrain::Rails.reset!
  end

  def draw(&block)
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw(&block)
    routes
  end

  def get(routes, path, method: "GET")
    status, headers, body = Rack::MockRequest.new(routes).request(method, path).then do |r|
      [r.status, r.headers, r.body]
    end
    seen = headers["x-upstream"] ? JSON.parse(body) : nil
    [status, seen, body]
  end

  def test_prefix_form_sends_the_path_and_everything_under_it
    routes = draw do
      cybertrain "/reports"
      get "/reports_page", to: "routing_test/pages#show"
    end
    assert_equal "/reports", get(routes, "/reports")[1]["path"]
    assert_equal "/reports/2024/summary.json", get(routes, "/reports/2024/summary.json")[1]["path"]
    assert_equal "DELETE", get(routes, "/reports/1", method: "DELETE")[1]["method"]
    assert_equal "rails", get(routes, "/reports_page")[2]
    assert_equal 404, get(routes, "/other")[0]
  end

  def test_prefix_form_names_the_route
    routes = draw { cybertrain "/reports" }
    assert_equal "/reports", routes.url_helpers.reports_path
  end

  def test_block_form_sends_only_the_routes_it_lists
    routes = draw do
      cybertrain do
        get "/feed/:id", as: :feed
        post "/ingest"
      end
    end
    assert_equal "/feed/9", get(routes, "/feed/9")[1]["path"]
    assert_equal "POST", get(routes, "/ingest", method: "POST")[1]["method"]
    assert_equal 404, get(routes, "/ingest")[0]
    assert_equal 404, get(routes, "/feed")[0]
    assert_equal "/feed/3", routes.url_helpers.feed_path(3)
  end

  def test_block_form_with_a_path_and_scope
    routes = draw do
      scope "/admin" do
        cybertrain "/tools" do
          get "/status"
          all "/files"
        end
      end
    end
    assert_equal "/admin/tools/status", get(routes, "/admin/tools/status")[1]["path"]
    assert_equal "/admin/tools/files/a/b", get(routes, "/admin/tools/files/a/b")[1]["path"]
  end

  def test_strip_prefix_inside_a_scope
    routes = draw do
      scope "/api" do
        cybertrain "/v2", strip_prefix: true
      end
    end
    assert_equal "/items", get(routes, "/api/v2/items")[1]["path"]
  end

  def test_root_form_takes_everything_rails_does_not
    routes = draw do
      get "/rails", to: "routing_test/pages#show"
      cybertrain "/"
    end
    assert_equal "rails", get(routes, "/rails")[2]
    assert_equal "/", get(routes, "/")[1]["path"]
    assert_equal "/any/thing", get(routes, "/any/thing")[1]["path"]
  end

  # Rails' own `resources` answer /reports.json; so do these.
  def test_a_format_reaches_the_application_too
    routes = draw do
      cybertrain "/reports"
      cybertrain "/users/:id/feed", constraints: { id: /\d+/ }
      cybertrain { all "/files", as: :files }
      cybertrain("/v1", strip_prefix: true) { all "/things" }
      cybertrain "/v2", strip_prefix: true
    end
    assert_equal "/reports.json", get(routes, "/reports.json")[1]["path"]
    assert_equal "/reports.turbo_stream", get(routes, "/reports.turbo_stream", method: "POST")[1]["path"]
    assert_equal 404, get(routes, "/reportsx")[0]
    assert_equal 404, get(routes, "/reports.")[0]
    assert_equal "/users/5/feed.json", get(routes, "/users/5/feed.json")[1]["path"]
    assert_equal 404, get(routes, "/users/a/feed.json")[0]
    assert_equal "/files.json", get(routes, "/files.json")[1]["path"]
    assert_equal "/things.json", get(routes, "/v1/things.json")[1]["path"]
    # Without the prefix nothing is left for the format to belong to.
    assert_equal 404, get(routes, "/v2.json")[0]
    assert_equal ["/reports", "/files"], [routes.url_helpers.reports_path, routes.url_helpers.files_path]
    assert_equal %w[files reports things v2], routes.named_routes.names.map(&:to_s).sort
  end

  # "/:username" matches no dot: /robots.txt is not a user's page.
  def test_a_path_that_ends_in_a_dynamic_segment_takes_no_format
    routes = draw do
      cybertrain "/users/:id"
      cybertrain { all "/teams/team-:id" }
      # One that is asked for.
      cybertrain { get "/people/:id.:format" }
      cybertrain "/pages(/:page)"
      cybertrain "/docs/*file", via: :get
      cybertrain { all "/:username" }
      cybertrain "/:username"
      # The path may end before what is optional.
      cybertrain "/:username(/posts)"
      cybertrain { all "/:username(/posts(/new))" }
      get "/robots.txt", to: "routing_test/pages#show", format: false
      get "/articles", to: "routing_test/pages#show"
      get "/users/5.json", to: "routing_test/pages#show", format: false
    end
    assert_equal "/ann", get(routes, "/ann")[1]["path"]
    assert_equal "/ann/posts.json", get(routes, "/ann/posts.json")[1]["path"]
    assert_equal "/people/5.json", get(routes, "/people/5.json")[1]["path"]
    assert_equal "rails", get(routes, "/robots.txt")[2]
    assert_equal "rails", get(routes, "/articles.json")[2]
    refute(routes.routes.any? { |route| route.path.spec.to_s.include?("ctrain_format") })
  end

  def test_a_format_follows_a_path_whose_every_end_is_fixed_text
    routes = draw do
      cybertrain "/reports(/daily)"
      cybertrain "(/news)"
      cybertrain "/teams/:id/posts(/drafts)"
    end
    %w[/reports.json /reports/daily.json /news.json /teams/5/posts.json /teams/5/posts/drafts.json].each do |path|
      assert_equal path, get(routes, path)[1]["path"]
    end
  end

  def test_a_formats_route_has_the_options_of_its_path
    routes = draw do
      cybertrain "/reports", via: :get, constraints: ->(request) { request.params["ok"] == "1" }
      cybertrain "/fixed", etag: true
    end
    assert_equal "/reports.json", get(routes, "/reports.json?ok=1")[1]["path"]
    assert_equal 404, get(routes, "/reports.json")[0]
    assert_equal 404, get(routes, "/reports.json?ok=1", method: "POST")[0]
    formats = routes.routes.select { |route| route.path.spec.to_s.start_with?("/fixed") }
    assert_equal [true], formats.map { |route| route.app.app.etag }.uniq
  end

  def test_needs_a_path_or_a_block
    assert_raises(ArgumentError) { draw { cybertrain } }
  end

  def etag_of(routes, path)
    app = Rack::ConditionalGet.new(Rack::ETag.new(routes, "no-cache"))
    Rack::MockRequest.new(app).get(path).headers["etag"]
  end

  def test_etag_on_one_route_or_all_of_them
    assert etag_of(draw { cybertrain { get "/fixed", etag: true } }, "/fixed")
    assert_nil etag_of(draw { cybertrain { get "/fixed" } }, "/fixed")
    assert etag_of(draw { cybertrain "/fixed", etag: true }, "/fixed")
    assert etag_of(draw { cybertrain(etag: true) { all "/fixed" } }, "/fixed")
    assert_nil etag_of(draw { cybertrain(etag: true) { get "/fixed", etag: false } }, "/fixed")
    assert etag_of(draw { cybertrain { match "/fixed", via: :get, etag: 100 } }, "/fixed")
  end

  # etag: is the proxy's, not a default Rails puts in params.
  def test_etag_is_not_a_route_default
    routes = draw { cybertrain { get "/fixed", etag: true } }
    route = routes.routes.find { |r| r.path.spec.to_s == "/fixed" }
    refute route.defaults.key?(:etag)
  end

  # The comparison run: with the routes off, the Rails route drawn after
  # the cybertrain one answers.
  def test_routes_off_let_a_later_rails_route_answer
    routes = draw do
      cybertrain "/reports"
      get "/reports", to: "routing_test/pages#show"
    end
    assert_equal "/reports", get(routes, "/reports")[1]["path"]
    Cybertrain::Rails.config.routes_enabled = false
    status, seen, body = get(routes, "/reports")
    assert_equal [200, nil, "rails"], [status, seen, body]
    assert_equal 404, get(routes, "/reports/1")[0]
  end

end
