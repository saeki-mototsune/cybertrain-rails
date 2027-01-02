require "rails_helper"

RSpec.describe "Mail", type: :request, cybertrain: true do
  include ActiveJob::TestHelper

  let(:mail) { ActionMailer::Base.deliveries.last }

  it "is in ActionMailer's deliveries" do
    expect { NoticeMailer.sold("a@example.com").deliver_now }.to change(ActionMailer::Base.deliveries, :count).by(1)
    expect(mail.subject).to eq "Sold"
    expect(mail.to).to eq ["a@example.com"]
    expect(mail.from).to eq ["shop@example.com"]
    expect(mail.cc).to eq ["cc@example.com"]
    expect(mail.html_part.body.to_s).to include("<p>To a@example.com</p>")
    expect(mail.text_part.body.to_s).to include("Sold to a@example.com")
    expect(mail.attachments.map(&:filename)).to eq ["list.csv"]
    expect(mail.attachments.first.decoded).to eq "a,b\n"
  end

  it "is empty at the start of the next" do
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "stands beside Rails' own" do
    RailsMailer.hello.deliver_now
    Cybertrain::Mailer.deliver(to: "b@example.com", subject: "Héllo", body: "Text")
    expect(ActionMailer::Base.deliveries.map(&:subject)).to eq %w[Hello Héllo]
    expect(mail.body.to_s).to eq "Text"
    ActionMailer::Base.deliveries.clear
  end

  it "have_enqueued_mail knows a mailer class" do
    expect { NoticeMailer.sold("a@example.com").deliver_later }.to have_enqueued_mail(NoticeMailer, :sold)
    expect { NoticeMailer.sold("a@example.com").deliver_later }.to have_enqueued_mail(NoticeMailer).once
    expect { nil }.not_to have_enqueued_mail(NoticeMailer, :sold)
    expect { NoticeMailer.sold("a@example.com").deliver_later }.not_to have_enqueued_mail(NoticeMailer, :bought)
    expect { RailsMailer.hello.deliver_later }.to have_enqueued_mail(RailsMailer, :hello)
  end

  it "have_enqueued_mail compares what the mailer was given" do
    sold = -> { NoticeMailer.sold("a@example.com").deliver_later(queue: :low) }
    expect(&sold).to have_enqueued_mail(NoticeMailer, :sold).with("a@example.com").on_queue("low")
    expect(&sold).to have_enqueued_mail(NoticeMailer, :sold).with(a_string_including("@"))
    expect(&sold).not_to have_enqueued_mail(NoticeMailer, :sold).with("b@example.com")
    expect(&sold).to have_enqueued_mail.with("a@example.com")
    expect { NoticeMailer.with(copy: "b@example.com").sold("a@example.com").deliver_later }
      .to have_enqueued_mail(NoticeMailer, :sold).with(params: { copy: "b@example.com" }, args: ["a@example.com"])
    expect { expect(&sold).not_to have_enqueued_mail(NoticeMailer) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /NoticeMailer\.sold with .*a@example\.com/)
  end

  it "a module's mail is delivered by perform_enqueued_jobs" do
    user = create(:user)
    perform_enqueued_jobs { post "/passwords", params: { email_address: user.email_address } }
    expect(mail.to).to eq [user.email_address]
    expect(mail.html_part.body.to_s).to include("https://blog.test/passwords/")
    expect { have_enqueued_mail(PasswordsMailer, :reset) }.to raise_error(Cybertrain::Rails::RSpec::NotSupported, /MailMessage/)
  end
end
