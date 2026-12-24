require "rails_helper"

# What rspec-rails generates for a controller whose code has moved: these
# types test Rails' own views and routes, so each says to leave it out.
RSpec.describe "articles/index", type: :view do
  it("renders") { render }
end

RSpec.describe "Articles", type: :routing do
  it "routes to #index" do
    expect(get: "/old/articles").to route_to("articles#index")
  end

  it "still routes what is Rails'" do
    expect(get: "/rails").to route_to("reports#index")
  end
end
