require "rails_helper"
require "capybara/rspec"

RSpec.describe "Articles", type: :system, cybertrain: true do
  before { driven_by :rack_test }

  it "visits a page by the helpers of both" do
    article = create(:article, title: "Hello")
    visit article_path(article)
    expect(page).to have_text("Hello")
    visit article_url(article)
    expect(page).to have_text("Hello")
    expect(article_url(article)).to end_with("#{setup_url.delete_suffix("/rails/setup")}/articles/#{article.id}")
  end
end
