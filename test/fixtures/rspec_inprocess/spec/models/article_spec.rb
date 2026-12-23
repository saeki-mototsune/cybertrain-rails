require "rails_helper"

RSpec.describe Article, type: :model do
  it "is the cybertrain class, and the group is tagged by itself" do |example|
    expect(described_class.superclass).to be Cybertrain::Model
    expect(example.metadata[:cybertrain]).to be true
  end

  it "is not valid without a title" do
    article = Article.new(title: nil, body: "a body long enough")
    expect(article).not_to be_valid
    expect(article).to be_invalid
    expect(article.errors[:title]).to include("can't be blank")
  end

  it "creates a record" do
    expect { Article.create!(title: "One", body: "a body long enough") }.to change(Article, :count).by(1)
  end

  it "does not see the record of the example before" do
    expect(Article.count).to eq 0
  end

  it "compares a relation with an array" do
    first = create(:article, created_at: 2.days.ago)
    second = create(:article, created_at: 1.day.ago)
    expect(Article.recent).to eq [second, first]
    expect(Article.recent).to match_array([first, second])
    expect(Article.recent).to contain_exactly(second, first)
    expect(Article.recent).not_to eq [first, second]
    expect(Article.recent).not_to match_array([first])
    expect(Article.where(title: "none")).to be_empty
  end

  it "destroys its comments" do
    article = create(:article, :commented)
    expect { article.destroy }.to change(Comment, :count).from(2).to(0)
  end
end

RSpec.describe Article, type: :model, cybertrain: false do
  it "is not tagged when the group says so" do |example|
    expect(example.metadata[:cybertrain]).to be false
  end
end

RSpec.describe "A title", type: :model do
  it "is no class, so not tagged" do |example|
    expect(example.metadata).not_to have_key(:cybertrain)
  end
end
