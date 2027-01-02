module Cybertrain
  module Rails
    module RSpec
      module MailAndJobs
        # The assertions of ActiveJob::TestHelper and ActionMailer::TestHelper
        # over both queues. Prepended to those modules, so they are first
        # wherever a group includes them. The counts include the
        # application's jobs; what cannot be asked of these is an error.
        module JobAssertions
          # Which of Active Job's jobs deliver a mail. MailAndJobs.chosen
          # knows it from any other Proc.
          class Mails < Proc; end

          def self.install
            return unless defined?(::ActiveJob::TestHelper)

            ::ActiveJob::TestHelper.prepend(Jobs)
            return unless defined?(::ActionMailer::Base)

            require "action_mailer/test_helper"
            ::ActionMailer::TestHelper.prepend(Mail)
          end

          module Jobs
            # assert_no_enqueued_jobs calls this one.
            def assert_enqueued_jobs(number, only: nil, except: nil, queue: nil, &block)
              test_adapter_for!("assert_enqueued_jobs")
              filter = { only: only, except: except, queue: queue }
              before = block ? [enqueued_jobs_with(**filter), MailAndJobs.queued] : [[], []]
              block&.call
              rails = enqueued_jobs_with(**filter) - before[0]
              actual = rails.count + MailAndJobs.chosen(MailAndJobs.queued - before[1], **filter).count
              assert_equal number, actual, "#{number} jobs expected, but #{actual} were enqueued"
            end

            def assert_enqueued_with(job: nil, args: nil, at: nil, queue: nil, priority: nil, &block)
              return super unless MailAndJobs.job?(job)

              matcher = HaveEnqueued.new(job.name, block_form: !block.nil?).at_least(1)
              matcher.only(nil) { |queued| queued[:kind] == job.name }
              matcher.with(*args) if args
              matcher.at(at.acts_like?(:time) ? ::RSpec::Matchers::BuiltIn::BeWithin.new(1).of(at) : at) if at
              matcher.on_queue(queue) if queue
              matcher.at_priority(priority) if priority
              assert matcher.matches?(block), -> { matcher.failure_message }
              nil
            end

            # assert_no_performed_jobs calls this one.
            def assert_performed_jobs(number, only: nil, except: nil, queue: nil, &block)
              test_adapter_for!("assert_performed_jobs")
              filter = { only: only, except: except, queue: queue }
              if block
                before = performed_jobs.size + MailAndJobs.performed.size
                perform_enqueued_jobs(**filter, &block)
                actual = performed_jobs.size + MailAndJobs.performed.size - before
              else
                actual = performed_jobs_with(**filter).count + MailAndJobs.chosen(MailAndJobs.performed, **filter).count
              end
              assert_equal number, actual, "#{number} jobs expected, but #{actual} were performed"
            end

            def assert_performed_with(job: nil, **, &)
              return super unless MailAndJobs.job?(job)

              RSpec.not_supported("assert_performed_with of a cybertrain job",
                                  "run it in perform_enqueued_jobs and check what it did")
            end

            # Runs the application's jobs as well as Active Job's: with a
            # block, those it enqueues; without one, all that wait. A job that
            # raises fails the example.
            def perform_enqueued_jobs(only: nil, except: nil, queue: nil, at: nil, &block)
              floor = block && MailAndJobs.last_id
              result = super
              MailAndJobs.perform(floor, only: only, except: except, queue: queue, at: at)
              result
            end

            private

            # Rails 7.1 has no such check: the adapter has no enqueued_jobs.
            def test_adapter_for!(assertion)
              require_active_job_test_adapter!(assertion) if respond_to?(:require_active_job_test_adapter!, true)
            end
          end

          # capture_emails, assert_emails and assert_no_emails deliver what
          # waits with deliver_enqueued_emails, and count the deliveries.
          module Mail
            # assert_no_enqueued_emails calls this one.
            def assert_enqueued_emails(number, &)
              assert_enqueued_jobs(number, only: Mails.new { |job| delivery_job_filter(job) }, &)
            end

            def deliver_enqueued_emails(queue: nil, at: nil, &)
              perform_enqueued_jobs(only: Mails.new { |job| delivery_job_filter(job) }, queue: queue, at: at, &)
            end

            def assert_enqueued_email_with(mailer, action, params: nil, args: nil, queue: nil, &block)
              if defined?(Cybertrain::Mailer::Parameterized) && mailer.is_a?(Cybertrain::Mailer::Parameterized)
                params = mailer.mailer_params
              elsif !MailAndJobs.mailer?(mailer)
                return super
              elsif !mailer.is_a?(Class)
                RSpec.not_supported("assert_enqueued_email_with(#{mailer}, ...)", "its queued mail does not name it")
              end
              args = Array(args) unless args.is_a?(Proc)
              matcher = MailAndJobs.enqueued_mail(mailer.to_s, action, block_form: !block.nil?).at_least(1)
              matcher.only("with params #{params.inspect} and arguments #{args.inspect}") do |job|
                given = MailAndJobs.mail_arguments(job)
                (params || {}) === given[0] && args === given[1]
              end
              matcher.on_queue(queue) if queue
              assert matcher.matches?(block), -> { matcher.failure_message }
              nil
            end
          end
        end
      end
    end
  end
end
