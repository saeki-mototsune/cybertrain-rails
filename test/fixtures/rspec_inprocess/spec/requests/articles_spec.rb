require "rails_helper"

RSpec.describe "Articles", type: :request, cybertrain: true do
  it "shows, creates and refuses" do
    article = create(:article, title: "Hello")
    get article_path(article)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Hello")
    post articles_path, params: { article: { title: "x", body: "y" } }
    expect(response).to redirect_to(new_session_path)
    get "/articles/0"
    expect(response).to have_http_status(:not_found)
  end

  it "has the path helpers of both" do
    article = create(:article)
    expect(article_path(id: article.id)).to eq "/articles/#{article.id}"
    expect(edit_article_path(article)).to eq "/articles/#{article.id}/edit"
    expect(articles_path(from: "2001-02-03")).to eq "/articles?from=2001-02-03"
    # Rails has a route of its own with the name.
    expect(setup_path).to eq "/rails/setup"
  end

  it "says that a stream needs the server" do
    expect { get "/exchange/events" }.to raise_error(Cybertrain::Rails::Error, /CYBERTRAIN_SPEC=server/)
  end
end
