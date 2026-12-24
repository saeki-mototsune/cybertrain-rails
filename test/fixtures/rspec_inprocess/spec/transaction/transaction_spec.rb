require "rails_helper"

RSpec.describe Article, type: :model do
  # Rows of a before hook belong to the example as well.
  before { create(:article, title: "From the hook") }

  it "sees its rows, which no other connection does" do
    expect(Article.count).to eq 1
    file = SQLite3::Database.new(Cybertrain.config.database_path, readonly: true)
    expect(file.get_first_value("SELECT COUNT(*) FROM articles")).to eq 0
  ensure
    file&.close
  end

  it "starts from none, though the application opens transactions of its own" do
    expect(Article.pluck(:title)).to eq ["From the hook"]
    Article.transaction { create(:article) }
    expect(Article.count).to eq 2
  end

  it "goes through a request in the same thread" do
    status, = Rails.application.call(Rack::MockRequest.env_for("/articles.json"))
    expect(status).to eq 200
  end

  it "refuses a request of another thread" do
    thread = Thread.new do
      Thread.current.report_on_exception = false
      Rails.application.call(Rack::MockRequest.env_for("/articles.json"))
    end
    expect { thread.value }
      .to raise_error(Cybertrain::Rails::InProcess::Error, /another thread.*Use cleanup = :deletion/m)
  end

  if ENV["SHARE_DB"] == "1"
    it "refuses a write of Active Record's" do
      expect { Legacy.create!(title: "x") }
        .to raise_error(Cybertrain::Rails::InProcess::Error, /Active Record writes \(INSERT.*use cleanup = :deletion/m)
    end
  else
    it "leaves Active Record to its own database" do
      Note.create!(text: "beside it")
    end

    it "whose rows are gone too" do
      expect(Note.count).to eq 0
    end
  end
end

# As tests that include Cybertrain::Rails::TestHelper are.
RSpec.describe "Without Rails' transactions", cybertrain: true do
  self.use_transactional_tests = false if respond_to?(:use_transactional_tests=)

  if ENV["SHARE_DB"] != "1"
    it("leaves a row") { Note.create!(text: "left") }
    it("which is gone") { expect(Note.count).to eq 0 }
  end
end
