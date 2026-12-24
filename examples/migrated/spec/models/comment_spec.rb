require 'rails_helper'

RSpec.describe Comment, type: :model do
  it { is_expected.to belong_to(:article) }
  it { is_expected.to validate_presence_of(:author) }
  it { is_expected.to validate_presence_of(:body) }

  it "belongs to the article it was made for" do
    comment = create(:comment)
    expect(comment.article).to be_a(Article)
    expect(comment.article.comments).to include(comment)
  end

  it "has timestamps" do
    freeze_time do
      expect(create(:comment).created_at).to eq(Time.current)
    end
  end
end
