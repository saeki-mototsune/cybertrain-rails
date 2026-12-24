require "rails_helper"

# In pairs: the first leaves something, the second must not find it.
RSpec.describe "What an example leaves", type: :request, cybertrain: true do
  before(:all) { @today = Time.now }

  it "the framework's own rows" do
    article = create(:article)
    get "/articles.json"
    post "/articles/#{article.id}/comments", params: { comment: { commenter: "Ann", body: "first" } }
    expect(Cybertrain::Rails::RSpec::MailAndJobs.queued.size).to eq 1
    expect(Cybertrain::Cache.fetch_int("articles/count", expires_in: 60) { 99 }).to eq 1
  end

  it "are gone" do
    expect(Cybertrain::Rails::RSpec::MailAndJobs.queued).to eq []
    get "/articles.json"
    expect(JSON.parse(response.body)).to eq []
    expect(Cybertrain::Cache.fetch_int("articles/count", expires_in: 60) { 99 }).to eq 0
  end

  it "a client past the rate limit" do
    11.times { post "/session", params: { email_address: "a@example.com", password: "wrong" } }
    follow_redirect!
    expect(response.body).to include("Try again later")
  end

  it "starts again" do
    post "/session", params: { email_address: "a@example.com", password: "wrong" }
    follow_redirect!
    expect(response.body).not_to include("Try again later")
  end

  it "mail, a locale and a time zone" do
    Cybertrain::Mailer.deliver(to: "a@example.com", subject: "s", body: "b")
    CybertrainI18n.locale = :ja
    expect(ActionMailer::Base.deliveries.size).to eq 1
  end

  it "are back" do
    expect(Cybertrain::Mailer.deliveries).to be_empty
    expect(ActionMailer::Base.deliveries).to be_empty
    expect(CybertrainI18n.locale).to eq :en
  end

  it "a journey never ended" do
    travel_to Time.utc(2001, 2, 3)
    expect(Time.now.year).to eq 2001
    expect(Cybertrain::Clock.now.year).to eq 2001
    get "/exchange/echo"
    expect(response.body).to include("time=#{Time.utc(2001, 2, 3).to_i}")
    expect(create(:article).created_at.year).to eq 2001
  end

  it "has ended" do
    expect(Time.now).to be_within(600).of(@today)
    expect(Cybertrain::Clock.now.to_i).to be_within(600).of(@today.to_i)
  end

  it "moves the application's clock back and forth" do
    freeze_time do
      held = Time.now
      expect(create(:article).created_at.to_i).to eq held.to_i
    end
    travel 3.days
    expect(create(:article).created_at.to_i).to be_within(60).of((@today + 3.days).to_i)
    travel_back
    expect(create(:article).created_at.to_i).to be_within(600).of(@today.to_i)
  end
end
