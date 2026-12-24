require 'rails_helper'

RSpec.describe Article, type: :model do
  describe "validations" do
    subject { build(:article) }

    it { is_expected.to be_valid }
    it { is_expected.to validate_presence_of(:title) }
    it { is_expected.to validate_length_of(:title).is_at_most(100) }
    it { is_expected.to validate_inclusion_of(:status).in_array(Article::STATUSES) }
    it { is_expected.to validate_numericality_of(:views).only_integer.is_greater_than_or_equal_to(0) }

    it "needs a body once it is published" do
      article = build(:article, :published, body: "")
      expect(article).not_to be_valid
      expect(article.errors[:body]).to include("must be written before publishing")
      expect(article.errors.full_messages).to eq(["Body must be written before publishing"])
    end

    it "takes a draft without a body" do
      expect(build(:article, body: nil)).to be_valid
    end

    it "adds a blank error for the title" do
      article = Article.new(title: " ")
      article.valid?
      expect(article.errors).to be_added(:title, :blank)
    end
  end

  describe "associations" do
    it { is_expected.to have_many(:comments).dependent(:destroy) }

    it "deletes its comments with it" do
      article = create(:article, :with_comments)
      expect { article.destroy }.to change(Comment, :count).by(-2)
    end
  end

  describe "scopes" do
    let!(:draft) { create(:article) }
    let!(:published) { create(:article, :published) }

    it "finds the published ones" do
      expect(Article.published).to eq([published])
      expect(Article.published).to contain_exactly(published)
    end

    it "lists the newest first" do
      expect(Article.newest_first).to eq([published, draft])
      expect(Article.newest_first.pluck(:title)).to eq([published.title, draft.title])
    end
  end

  it "has defaults" do
    expect(Article.new).to have_attributes(status: "draft", views: 0, published_on: nil)
  end

  it "strips the title" do
    expect(create(:article, title: "  Hello ").title).to eq("Hello")
  end

  describe "#publish!" do
    it "publishes today" do
      article = create(:article)
      travel_to(Time.zone.local(2027, 1, 2, 12)) { article.publish! }
      expect(article.reload).to be_published
      expect(article.published_on).to eq(Date.new(2027, 1, 2))
    end

    it "raises without a body" do
      article = create(:article, body: "")
      expect { article.publish! }.to raise_error(ActiveRecord::RecordInvalid, /Body must be written/)
      expect(article.reload).not_to be_published
    end
  end

  describe "#summary" do
    it "shortens a long body" do
      article = build(:article, body: "word " * 20)
      expect(article.summary).to end_with("...")
      expect(article.summary.length).to be <= 40
    end

    it "is empty without a body" do
      expect(Article.new.summary).to eq("")
    end
  end

  it "raises for a missing record" do
    expect { Article.find(0) }.to raise_error(ActiveRecord::RecordNotFound)
  end
end
