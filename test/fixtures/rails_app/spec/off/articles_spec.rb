require "rails_helper"

# Run with CYBERTRAIN_ROUTES=off: tagged, yet in a transaction, against the
# Rails route drawn after the cybertrain one.
RSpec.describe "Articles with the routes off", type: :request do
  it "reaches the Rails controller" do
    get "/both"
    expect(response.body).to eq("hello from rails")
    expect(run_in_transaction?).to be(true)
    Article.create!(title: "rolled back")
  end

  it "starts no server" do
    expect(Cybertrain::Rails.supervisor.pid).to be_nil
    expect(Cybertrain::Rails.config.test_clock).to be(false)
  end
end
