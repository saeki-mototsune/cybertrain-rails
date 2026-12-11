require "rails_helper"

RSpec.describe "An untagged group", type: :request do
  it "runs in a transaction the server cannot see into" do
    expect(run_in_transaction?).to be(true)
    expect(Article.pluck(:title)).to eq(["from a fixture"])
    Article.create!(title: "rolled back")
    expect(Article.count).to eq(2)
    # Started here too, so the file runs alone: start_server leaves the
    # example's transaction as it is.
    Cybertrain::Rails::TestHelper.start_server
    expect(server_sees["articles"]).to eq(["from a fixture"])
  end

  it "tags a single example", cybertrain: true do
    expect(run_in_transaction?).to be(false)
    Article.create!(title: "single")
    expect(server_sees["articles"]).to eq(["from a fixture", "single"])
  end

  context "with a tagged context inside", cybertrain: true do
    it "runs that context outside a transaction" do
      expect(self.class.use_transactional_tests).to be(false)
      Article.create!(title: "nested")
      expect(server_sees["articles"]).to eq(["from a fixture", "nested"])
    end
  end

  it "rolls back again after a tagged example" do
    expect(run_in_transaction?).to be(true)
    expect(Article.pluck(:title)).to eq(["from a fixture"])
    Article.create!(title: "rolled back too")
  end
end
