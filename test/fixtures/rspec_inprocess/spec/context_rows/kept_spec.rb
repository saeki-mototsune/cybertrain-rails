require "rails_helper"

RSpec.describe Product, "in a table that is kept", type: :model do
  before(:all) do
    Cybertrain::Rails::TestHelper.keep_tables = ["products"]
    Product.create!(name: "Tea", status: "draft", quantity: 1)
  end

  after(:all) do
    Product.delete_all
    Cybertrain::Rails::TestHelper.keep_tables = []
  end

  it("is there") { expect(Product.count).to eq 1 }
  it("is there in the next") { expect(Product.count).to eq 1 }
end

RSpec.describe Product, "of after(:all)", type: :model do
  after(:all) { Product.create!(name: "Milk", status: "draft", quantity: 1) }

  it("writes nothing") { expect(Product.count).to eq 0 }
end

RSpec.describe "The group after it", type: :model do
  it("finds nothing") { expect(Product.count).to eq 0 }
end

RSpec.describe Product, "written after the example", type: :model do
  around do |example|
    example.run
    Product.create!(name: "Late", status: "draft", quantity: 1)
  end

  it("is tagged") { nil }
  it("is not there in the next") { expect(Product.count).to eq 0 }
end

# DatabaseCleaner's, or one's own, cleans Active Record's database alone.
RSpec.describe Product, "with cleanup = nil", type: :model do
  before(:all) { Cybertrain::Rails::TestHelper.cleanup = nil }
  after(:all) { Cybertrain::Rails::TestHelper.cleanup = :deletion }

  it "leaves its rows and jobs" do
    Product.create!(name: "Tea", status: "draft", quantity: 1)
    RestockJob.perform_later("name" => "Milk")
  end

  it "has them until InProcess.clean_database!" do
    left = -> { [Product.count, Cybertrain::Rails::RSpec::MailAndJobs.queued.size] }
    expect(left.call).to eq [1, 1]
    Cybertrain::Rails::InProcess.clean_database!
    # A shared database is left to what cleans Rails'.
    expect(left.call).to eq [ENV["SHARE_DB"] == "1" ? 1 : 0, 0]
  end
end
