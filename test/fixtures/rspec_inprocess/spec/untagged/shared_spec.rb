require "rails_helper"

# With SHARE_DB=1: both write to one SQLite file, through two copies of the
# library.
[{}, { cybertrain: true }].each do |tag|
  RSpec.describe "Both write, #{tag}", type: :model, **tag do
    5.times do |n|
      it "writes, #{n}" do
        3.times do |i|
          Note.create!(text: "x" * 3000)
          Article.create!(title: "One #{i}", body: "a body long enough" * 200)
        end
        expect([Note.count, Legacy.count, Article.count]).to eq [3, 3, 3]
      end

      it "finds nothing, #{n}" do
        expect([Note.count, Article.count]).to eq [0, 0]
      end
    end

    it "is refused inside a transaction of the other's" do
      error = Cybertrain::Rails::InProcess::Error
      expect { Note.transaction { Article.create!(title: "One", body: "a body long enough") } }
        .to raise_error(error, /Active Record has a transaction open/)
      expect { Article.transaction { Note.create!(text: "x") } }.to raise_error(error, /inside a transaction of the cybertrain/)
    end

    # rspec-rails 8.1.1 runs an example in Rails' executor, which turns
    # Active Record's query cache on.
    it "counts again after the other's write" do
      Note.connection_pool.enable_query_cache!
      expect { Article.create!(title: "One", body: "a body long enough") }.to change(Legacy, :count).by(1)
    end

    it "leaves the file whole" do
      expect(Note.connection.select_value("PRAGMA integrity_check")).to eq "ok"
      expect([Note.count, Article.count]).to eq [0, 0]
    end
  end
end

# A request that only reads: its connection sees the example's rows too.
RSpec.describe "An untagged request on the shared database", type: :request do
  2.times do |n|
    it "answers with the example's rows, #{n}" do
      Legacy.create!(title: "Row #{n}", body: "a body long enough")
      get "/articles.json"
      expect(JSON.parse(response.body).map { |article| article["title"] }).to eq ["Row #{n}"]
    end
  end
end
