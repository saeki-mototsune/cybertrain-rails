require "rails_helper"

# A controller that stays with Rails keeps rspec-rails' own group.
RSpec.describe ReportsController, type: :controller do
  controller(ActionController::Base) do
    def index = render(plain: "anonymous")
  end

  it "has Rails' anonymous controllers" do |example|
    get :index
    expect(response.body).to eq "anonymous"
    expect(example.metadata).not_to have_key(:cybertrain)
  end
end
