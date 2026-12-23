require "rails_helper"

# With SHARE_DB=1: rows of Active Record's, which rspec-rails leaves alone.
RSpec.describe "Rails' rows of before(:all)", type: :model do
  before(:all) { Note.create!(text: "for all") }

  it("are there") { expect(Note.count).to eq 1 }

  it "are there until cybertrain writes" do
    expect(Note.count).to eq 1
    Product.create!(name: "Tea", status: "draft", quantity: 1)
  end

  it("are gone") { expect(Note.count).to eq 0 }
end
