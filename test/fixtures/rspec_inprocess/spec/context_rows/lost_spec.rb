require "rails_helper"

# One example: nobody misses the rows.
RSpec.describe Product, "with one example", type: :model do
  before(:all) { Product.create!(name: "Tea", status: "draft", quantity: 1) }

  it("finds them") { expect(Product.count).to eq 1 }
end

RSpec.describe Product, "with rows of before(:all)", type: :model do
  before(:all) { Product.create!(name: "Tea", status: "draft", quantity: 1) }

  describe "in the first example" do
    it("are there") { expect(Product.count).to eq 1 }
  end

  describe "in the next" do
    it("are not") { expect(Product.count).to eq 0 }
  end
end

RSpec.describe Product, "again", type: :model do
  before(:all) { Product.create!(name: "Tea", status: "draft", quantity: 1) }

  it("is not named") { expect(Product.count).to eq 1 }
  it("is not named either") { expect(Product.count).to eq 0 }
end
