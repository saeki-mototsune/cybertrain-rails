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

  it "takes a record as the place a response redirects to" do
    article, other = create_list(:article, 2)
    post article_comments_path(article), params: { comment: { commenter: "Ann", body: "Well said" } }
    expect(response).to redirect_to(article)
    expect(response).not_to redirect_to(other)
  end

  it "has the path helpers of both" do
    article = create(:article)
    expect(article_path(id: article.id)).to eq "/articles/#{article.id}"
    expect(edit_article_path(article)).to eq "/articles/#{article.id}/edit"
    expect(articles_path(from: "2001-02-03")).to eq "/articles?from=2001-02-03"
    # Rails has a route of its own with the name.
    expect(setup_path).to eq "/rails/setup"
  end

  it "has the URL helpers of both, on the host of the requests" do
    article = create(:article)
    expect(article_url(article)).to eq "http://www.example.com/articles/#{article.id}"
    expect(setup_url).to eq "http://www.example.com/rails/setup"
    expect(articles_url(from: "x", host: "other.example")).to eq "http://other.example/articles?from=x"
  end

  it "follows host! and https!" do
    article = create(:article)
    host! "blog.example"
    https!
    expect(article_url(article)).to eq "https://blog.example/articles/#{article.id}"
    get article_url(article)
    expect(response).to have_http_status(:ok)
  end

  it "says that a stream needs the server" do
    expect { get "/exchange/events" }.to raise_error(Cybertrain::Rails::Error, /CYBERTRAIN_SPEC=server/)
  end
end
