require "rails_helper"

RSpec.describe "Untagged", type: :model do
  it "reads and writes nothing" do
    expect(Article.count).to eq 0
    Note.create!(text: "in Rails' transaction")
  end

  it "writes through cybertrain" do
    Article.create!(title: "One", body: "a body long enough")
    Note.create!(text: "beside it")
  end

  it "writes and travels" do
    expect(Article.count).to eq 0
    expect(Note.count).to eq 0
    travel_to Time.utc(2001, 2, 3)
    Article.create!(title: "Two", body: "a body long enough")
    Article.first.update(title: "Three")
  end

  it "finds nothing" do
    expect(Article.count).to eq 0
    expect(Time.now.year).to be > 2001
  end
end

# Rails loads a group's fixtures once, outside its transaction.
RSpec.describe "Untagged with fixtures", type: :model do
  fixtures :notes

  it "writes" do
    Article.create!(title: "One", body: "a body long enough")
    expect(notes(:one).text).to eq "from a fixture"
  end

  it "has its fixtures again" do
    expect(Note.pluck(:text)).to eq ["from a fixture"]
  end
end

# Without Rails' helpers.
RSpec.describe "A plain group" do
  it "writes" do
    Article.create!(title: "One", body: "a body long enough")
  end

  it "finds nothing" do
    expect(Article.count).to eq 0
  end
end
