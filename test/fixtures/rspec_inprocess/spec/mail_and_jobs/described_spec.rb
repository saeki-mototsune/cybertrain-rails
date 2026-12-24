require "rails_helper"

RSpec.describe NoticeMailer, type: :mailer do
  let(:mail) { described_class.sold("a@example.com") }

  it "is tagged by itself, so its views are there" do |example|
    expect(example.metadata[:cybertrain]).to be true
    expect { mail.deliver_now }.to change(ActionMailer::Base.deliveries, :size).by(1)
    expect(mail.subject).to eq "Sold"
    expect(mail.to).to eq ["a@example.com"]
    expect(mail.html_part.body.encoded).to include("To a@example.com")
  end
end

RSpec.describe RestockJob, type: :job do
  it "runs, and is enqueued" do
    described_class.perform_now("name" => "Tea")
    expect(Product.pluck(:name)).to eq ["Tea"]
    expect { described_class.perform_later("name" => "Milk") }.to have_enqueued_job(described_class)
  end
end

RSpec.describe CommentsHelper, type: :helper do
  it "is on helper" do
    expect(helper.comment_author(build(:comment, commenter: "Ann <b>")).to_s).to include("Ann &lt;b&gt;")
  end
end

RSpec.describe RailsMailer, type: :mailer do
  it "stays with Rails" do |example|
    expect(example.metadata).not_to have_key(:cybertrain)
    expect(described_class.hello.subject).to eq "Hello"
  end
end
