require "rails_helper"

RSpec.describe "A system spec", type: :system, cybertrain: true do
  before { driven_by :rack_test }

  it "commits what it creates for the server" do
    expect(run_in_transaction?).to be(false)
    Article.create!(title: "from a system spec")
    visit "/ctrain/articles"
    expect(JSON.parse(page.body)["articles"]).to eq(["from a fixture", "from a system spec"])
  end
end
