require "rails_helper"

RSpec.describe "Jobs", type: :request, cybertrain: true do
  include ActiveJob::TestHelper

  let(:refused) { raise_error(RSpec::Expectations::ExpectationNotMetError) }

  it "have_enqueued_job counts the application's" do
    expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob)
    expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).with(name: "Tea").once
    expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).with(hash_including("name" => /T/))
    expect { nil }.not_to have_enqueued_job(RestockJob)
    expect { NotifyCommentJob.perform_later("comment_id" => 1) }.not_to have_enqueued_job(RestockJob)
    expect { 2.times { RestockJob.perform_later("name" => "Tea") } }.to have_enqueued_job(RestockJob).exactly(:twice)
    expect(RestockJob).to have_been_enqueued.at_least(5).times
    expect(NotifyCommentJob).to have_been_enqueued.with("comment_id" => 1)
  end

  it "with compares each argument, a record as a record" do
    tea = Product.create!(name: "Tea", status: "draft", quantity: 1)
    milk = Product.create!(name: "Milk", status: "draft", quantity: 1)
    expect { CountJob.perform_later(tea, 3, note: "new") }.to have_enqueued_job(CountJob).with(tea, 3, note: "new")
    expect { CountJob.perform_later(tea, 3) }.to have_enqueued_job(CountJob).with(tea, be > 2)
    expect { CountJob.perform_later(tea, 3) }.to have_enqueued_job(CountJob).with { |product, _| expect(product.name).to eq "Tea" }
    expect { expect { CountJob.perform_later(tea, 3) }.to have_enqueued_job(CountJob).with(milk, 3) }.to refused
    expect { expect { CountJob.perform_later(tea, 3) }.to have_enqueued_job(CountJob).with(tea) }.to refused
    perform_enqueued_jobs { CountJob.perform_later(milk, 7) }
    expect(Product.find(milk.id).quantity).to eq 7
  end

  it "and refuses what is not so" do
    expect { expect { nil }.to have_enqueued_job(RestockJob) }.to refused
    expect { expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).with("name" => "Milk") }.to refused
    expect { expect { RestockJob.perform_later("name" => "Tea") }.not_to have_enqueued_job(RestockJob) }.to refused
    expect { expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).twice }.to refused
    expect { expect(NotifyCommentJob).to have_been_enqueued }.to refused
  end

  it "passes what a handler of its own was given, JSON or not" do
    Cybertrain::Job.register("plain") { |_text| nil }
    ["null", "[1]", "", "tea"].each { |text| Cybertrain::Job.enqueue("plain", text) }
    expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).with("name" => "Tea")
    expect { expect { Cybertrain::Job.enqueue("plain", "null") }.to have_enqueued_job(RestockJob) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /plain with nil/)
  end

  it "at a time" do
    freeze_time do
      expect { RestockJob.perform_in(60, "name" => "Tea") }.to have_enqueued_job(RestockJob).at(60.seconds.from_now)
      expect { RestockJob.perform_later("name" => "Tea") }.to have_enqueued_job(RestockJob).at(:no_wait)
    end
  end

  it "leaves Active Job's to rspec-rails" do
    expect { RailsJob.perform_later("a") }.to have_enqueued_job(RailsJob).with("a")
    expect(RailsJob).to have_been_enqueued.with("a")
    expect { RailsJob.perform_later("a") }.not_to have_enqueued_job(RestockJob)
  end

  it "perform_enqueued_jobs runs them" do
    perform_enqueued_jobs { RestockJob.perform_later("name" => "Tea") }
    expect(Product.pluck(:name)).to eq ["Tea"]
    RestockJob.perform_later("name" => "Milk")
    expect(Product.count).to eq 1
    perform_enqueued_jobs
    expect(Product.count).to eq 2
  end

  it "perform_enqueued_jobs only: runs those alone" do
    RailsJob.ran.clear
    perform_enqueued_jobs(only: RestockJob) do
      RailsJob.perform_later("a")
      RestockJob.perform_later("name" => "Tea")
    end
    expect([RailsJob.ran, Product.count]).to eq [[], 1]
    perform_enqueued_jobs(only: RailsJob) do
      RailsJob.perform_later("a")
      RestockJob.perform_later("name" => "Milk")
    end
    expect([RailsJob.ran, Product.count]).to eq [["a"], 1]
  end

  it "a job that raises fails the example" do
    expect { perform_enqueued_jobs { RestockJob.perform_later("name" => "none") } }.to raise_error(/no such product/)
  end

  it "says what it cannot" do
    unsupported = Cybertrain::Rails::RSpec::NotSupported
    expect { expect { nil }.to have_performed_job(RestockJob) }.to raise_error(unsupported, /perform_enqueued_jobs/)
    expect { have_enqueued_job(RestockJob).on_queue("low") }.to raise_error(unsupported, /no queues/)
  end
end
