require "rails_helper"

RSpec.describe "Articles through cybertrain", type: :request do
  it "is tagged and runs outside a transaction" do
    expect(self.class.use_transactional_tests).to be(false)
    expect(run_in_transaction?).to be(false)
  end

  it "commits the rows it creates, so the server sees them" do
    Article.create!(title: "created in the example")
    expect(server_sees["articles"]).to eq(["from a fixture", "created in the example"])
    expect(server_sees["test_clock"]).to eq("1")
  end

  # Active Record's query cache, on in an example since rspec-rails 8.1.1,
  # does not hear of the server's writes.
  it "counts the rows the server creates" do
    expect { get "/ctrain/create" }.to change(Article, :count).by(1)
  end

  it "finds the rows of the previous example gone, the fixtures loaded again" do
    expect(Article.pluck(:title)).to eq(["from a fixture"])
    expect(Category.pluck(:name)).to eq(["kept"])
  end

  it "takes a record as the place a response redirects to" do
    article = Article.create!(title: "moved")
    get "/ctrain/moved/#{article.id}"
    expect(response).to redirect_to(article)
    expect(response).to redirect_to(action: "index", controller: "hello", id: article.id)
    expect(response).not_to redirect_to(Article.first)
  end

  it "sends the time a test travelled to" do
    expect(server_sees["test_time"]).to be_nil
    travel_to(Time.utc(2001, 2, 3, 4, 5, 6)) do
      expect(server_sees["test_time"]).to eq(Time.utc(2001, 2, 3, 4, 5, 6).to_i.to_s)
    end
    expect(server_sees("/ctrain/x")["test_time"]).to be_nil
  end

  it "never forwards a test time the client sent" do
    get "/ctrain/x", headers: { "X-Cybertrain-Test-Time" => "1" }
    expect(JSON.parse(response.body)["test_time"]).to be_nil
  end
end
