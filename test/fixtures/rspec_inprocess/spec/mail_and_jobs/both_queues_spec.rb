require "rails_helper"

# What names no class, and Active Job's and Action Mailer's own assertions:
# the application's jobs and mail count beside Rails'.
RSpec.describe "Both queues", type: :request, cybertrain: true do
  include ActionMailer::TestHelper

  let(:refused) { raise_error { |error| expect(error).to be_a(RSpec::Expectations::ExpectationNotMetError).or be_a(Minitest::Assertion) } }
  let(:unsupported) { raise_error(Cybertrain::Rails::RSpec::NotSupported) }

  def job = RestockJob.perform_later("name" => "Tea")
  def mail = NoticeMailer.sold("a@example.com").deliver_later
  def rails_job = RailsJob.perform_later("a")
  def rails_mail = RailsMailer.hello.deliver_later

  describe "a matcher without a class" do
    it "refuses a job of either" do
      expect { expect { job }.not_to have_enqueued_job }.to refused
      expect { expect { job }.not_to enqueue_job }.to refused
      expect { expect { rails_job }.not_to have_enqueued_job }.to refused
      expect { expect { mail }.not_to have_enqueued_job }.to refused
      expect { nil }.not_to have_enqueued_job
      expect { expect { nil }.to have_enqueued_job }.to refused
    end

    it "counts both" do
      expect { job }.to have_enqueued_job
      expect { rails_job }.to have_enqueued_job
      expect { [job, rails_job] }.to have_enqueued_job.twice
      expect { expect { [job, rails_job] }.to have_enqueued_job }.to refused
    end

    it "compares the arguments of both" do
      expect { [job, rails_job] }.to have_enqueued_job.with("name" => "Tea")
      expect { [job, rails_job] }.to have_enqueued_job.with("a")
      expect { [job, rails_job] }.not_to have_enqueued_job.with("b")
      expect { expect { rails_job }.not_to have_enqueued_job.with("a") }.to refused
    end

    it "knows the queues and priorities of both" do
      expect { rails_job }.to have_enqueued_job.on_queue("default")
      expect { rails_job }.not_to have_enqueued_job.on_queue("low")
      low = RestockJob.set(queue: :low, priority: 5)
      expect { [low.perform_later("name" => "Tea"), rails_job] }.to have_enqueued_job.on_queue(:low)
      expect { [low.perform_later("name" => "Tea"), rails_job] }.to have_enqueued_job.at_priority(5)
      expect { job }.not_to have_enqueued_job.on_queue("low")
      expect { job }.not_to have_enqueued_job.at_priority(5)
      expect { expect { low.perform_later("name" => "Tea") }.not_to have_enqueued_job.on_queue("low") }.to refused
    end

    it "refuses a mail of either" do
      expect { expect { mail }.not_to have_enqueued_mail }.to refused
      expect { expect { mail }.not_to have_enqueued_email }.to refused
      expect { expect { mail }.not_to enqueue_mail }.to refused
      expect { expect { rails_mail }.not_to have_enqueued_mail }.to refused
      expect { [job, rails_job] }.not_to have_enqueued_mail
      expect { [mail, rails_mail] }.to have_enqueued_mail.twice
      user = create(:user)
      expect { expect { post "/passwords", params: { email_address: user.email_address } }.not_to have_enqueued_mail }.to refused
    end

    it "refuses what it cannot see of a job that ran" do
      expect { perform_enqueued_jobs { rails_job } }.to have_performed_job
      expect { expect { perform_enqueued_jobs { job } }.not_to have_performed_job }.to unsupported
      expect { expect(RestockJob).not_to have_been_performed }.to unsupported
    end
  end

  describe "the count" do
    it "is exactly one, as rspec-rails'" do
      expect { expect { 2.times { job } }.to have_enqueued_job(RestockJob) }.to refused
      expect { expect { 2.times { mail } }.to have_enqueued_mail(NoticeMailer, :sold) }.to refused
      expect { expect(RestockJob).to have_been_enqueued }.to refused
      expect(RestockJob).to have_been_enqueued.twice
    end

    it "is at least one, negated, whatever was asked" do
      expect { expect { job }.not_to have_enqueued_job(RestockJob).exactly(2).times }.to refused
      expect { expect { job }.not_to have_enqueued_job.exactly(2).times }.to refused
      expect { expect(RestockJob).not_to have_been_enqueued.exactly(5).times }.to refused
    end
  end

  describe "Active Job's assertions" do
    it "assert_no_enqueued_jobs" do
      assert_no_enqueued_jobs { nil }
      expect { assert_no_enqueued_jobs { job } }.to refused
      expect { assert_no_enqueued_jobs { rails_job } }.to refused
      expect { assert_no_enqueued_jobs(only: RestockJob) { job } }.to refused
      expect { assert_no_enqueued_jobs(except: RailsJob) { job } }.to refused
      expect { assert_no_enqueued_jobs(only: ActionMailer::MailDeliveryJob) { mail } }.to refused
      assert_no_enqueued_jobs(only: RailsJob) { job }
      assert_no_enqueued_jobs(except: RestockJob) { job }
      expect { assert_no_enqueued_jobs }.to refused
    end

    it "assert_enqueued_jobs" do
      assert_enqueued_jobs(2) { [job, rails_job] }
      expect { assert_enqueued_jobs(1) { [job, rails_job] } }.to refused
      assert_enqueued_jobs(1, only: [RestockJob]) { [job, rails_job] }
      expect { assert_enqueued_jobs(1, only: ->(_) { true }) { job } }.to unsupported
      assert_enqueued_jobs(0, queue: "low") { job }
      assert_enqueued_jobs(1, queue: "low") { [job, RestockJob.set(queue: :low).perform_later("name" => "Milk")] }
    end

    it "assert_enqueued_with" do
      assert_enqueued_with(job: RestockJob, args: [{ "name" => "Tea" }]) { job }
      assert_enqueued_with(job: RestockJob)
      expect { assert_enqueued_with(job: RestockJob, args: [{ "name" => "Milk" }]) { job } }.to refused
      expect { assert_enqueued_with(job: RestockJob) { nil } }.to refused
      expect { assert_enqueued_with(job: RestockJob, at: 1.hour.from_now) { job } }.to refused
      expect { assert_enqueued_with(job: RestockJob, queue: "low") { job } }.to refused
      assert_enqueued_with(job: RestockJob, queue: "low", priority: 2) do
        RestockJob.set(queue: :low, priority: 2).perform_later("name" => "Tea")
      end
      expect { assert_enqueued_with(job: RailsJob) { job } }.to refused
      assert_enqueued_with(job: RailsJob, args: ["a"]) { rails_job }
    end

    it "assert_performed_jobs, assert_no_performed_jobs and assert_performed_with" do
      assert_performed_jobs(2) { [job, rails_job] }
      expect { assert_no_performed_jobs { RestockJob.perform_later("name" => "Milk") } }.to refused
      expect { assert_no_performed_jobs(only: RestockJob) { RestockJob.perform_later("name" => "Rice") } }.to refused
      expect { assert_no_performed_jobs }.to refused
      assert_no_performed_jobs(only: RailsJob) { RestockJob.perform_later("name" => "Salt") }
      expect { assert_performed_with(job: RestockJob) { job } }.to unsupported
      assert_performed_with(job: RailsJob, args: ["a"]) { rails_job }
    end

    it "perform_enqueued_jobs but for some" do
      perform_enqueued_jobs(except: RestockJob) { [job, rails_job] }
      expect(Product.count).to eq 0
      perform_enqueued_jobs(queue: "low")
      expect(Product.count).to eq 0
      perform_enqueued_jobs(at: 1.hour.from_now) { RestockJob.set(wait: 2.hours).perform_later("name" => "Milk") }
      expect(Product.count).to eq 0
      perform_enqueued_jobs(queue: "default")
      expect(Product.count).to eq 2
    end
  end

  describe "Action Mailer's assertions" do
    it "assert_enqueued_emails and assert_no_enqueued_emails" do
      assert_enqueued_emails(2) { [mail, rails_mail, job] }
      expect { assert_no_enqueued_emails { mail } }.to refused
      expect { assert_no_enqueued_emails }.to refused
      expect { assert_enqueued_emails(1) { [mail, mail] } }.to refused
      assert_no_enqueued_emails { [job, rails_job] }
      assert_enqueued_email_with(NoticeMailer, :sold, args: ["a@example.com"]) { mail }
      assert_enqueued_email_with(NoticeMailer, :sold, args: ->(args) { args[0].include?("@") }) { mail }
      expect { assert_enqueued_email_with(NoticeMailer, :sold) { mail } }.to refused
      expect { assert_enqueued_email_with(NoticeMailer, :sold, args: "a@example.com", queue: "low") { mail } }.to refused
      given = NoticeMailer.with(copy: "b@example.com")
      assert_enqueued_email_with(given, :sold, args: "a@example.com") { given.sold("a@example.com").deliver_later }
      expect { assert_enqueued_email_with(given, :sold, args: "a@example.com") { mail } }.to refused
      expect { assert_enqueued_email_with(PasswordsMailer, :reset) { nil } }.to unsupported
      assert_enqueued_email_with(RailsMailer, :hello) { rails_mail }
    end

    it "assert_emails, assert_no_emails and capture_emails" do
      assert_emails(2) { [mail, rails_mail, job] }
      expect { assert_no_emails { mail } }.to refused
      expect { assert_no_emails { NoticeMailer.sold("a@example.com").deliver_now } }.to refused
      expect(capture_emails { mail }.map(&:subject)).to eq ["Sold"]
      expect(Product.count).to eq 0
    end
  end
end

# In a group of any type, whichever module comes first.
RSpec.describe "Both queues, a plain group", cybertrain: true do
  include ActiveJob::TestHelper

  it "counts there too" do
    expect { expect { RestockJob.perform_later("name" => "Tea") }.not_to have_enqueued_job }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError)
    perform_enqueued_jobs
    expect(Product.count).to eq 1
  end
end
