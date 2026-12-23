require "rails_helper"

RSpec.describe Article, type: :model do
  before(:all) { @today = Time.now }

  it "raises half-way" do
    travel_to Time.utc(2001, 2, 3)
    create(:article)
    Note.create!(text: "left")
    raise "half-way"
  end

  it "raises in a transaction of the application's" do
    Article.transaction do
      create(:article)
      raise "in a transaction"
    end
  end

  it "starts clean" do
    expect(Article.count).to eq 0
    expect(Note.count).to eq 0
    expect(Time.now).to be_within(600).of(@today)
    expect(create(:article).created_at.to_i).to be_within(600).of(@today.to_i)
  end
end
