require "rails_helper"

RSpec.describe Comment, type: :model do
  it "builds, creates and follows an association" do
    built = build(:comment)
    expect(built).not_to be_persisted
    comment = create(:comment)
    expect(comment).to be_persisted
    expect(comment.reload.article).to eq Article.find(comment.article_id)
    expect(comment.article.title).to match(/\AArticle \d+\z/)
  end

  it "has traits, sequences, lists and overrides" do
    article = create(:article, :commented, title: "Mine")
    expect(article.title).to eq "Mine"
    expect(article.comments.count).to eq 2
    expect(build(:article, :short)).not_to be_valid
    expect(create_list(:article, 3).map(&:title).uniq.size).to eq 3
    expect(attributes_for(:comment)).to eq(commenter: "Ann", body: "first")
  end

  it "build_stubbed answers a record with an id that no database has" do
    article = build_stubbed(:article)
    expect(article.id).to be > 1000
    expect(article).to be_persisted
    expect(article).not_to be_new_record
    expect(Article.count).to eq 0
    expect(build_stubbed(:comment, article: article).article).to be article
    expect { article.save }.to raise_error(/stubbed/)
  end
end
