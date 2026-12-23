require "rails_helper"

# With ArticlesController in config.cybertrain.spec_keep_rails.
RSpec.describe ArticlesController, type: :controller do
  it "is Rails'" do
    expect(described_class).to be < ActionController::Base
  end
end

RSpec.describe CybertrainArticlesController, type: :controller do
  it "is cybertrain's" do
    get :index
    expect(response.body).to include "<html"
  end
end
