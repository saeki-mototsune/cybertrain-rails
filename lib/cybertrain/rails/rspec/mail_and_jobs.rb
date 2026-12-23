module Cybertrain
  module Rails
    module RSpec
      # Mail and jobs of the cybertrain application under the names Rails'
      # specs use: ActionMailer::Base.deliveries, have_enqueued_job,
      # have_enqueued_mail, perform_enqueued_jobs. The job classes and
      # mailers of Rails go to rspec-rails' and Active Job's as before.
      module MailAndJobs
        MAIL_KIND = "cybertrain mail".freeze

        # Prepended to Cybertrain::Mailer's singleton class.
        module Deliveries
          def store_delivery(message)
            super.tap { MailAndJobs.deliver(message) }
          end
        end

        class << self
          def install
            return if @installed

            @installed = true
            @delivered = []
            return unless Cybertrain.const_defined?(:Mailer)

            Cybertrain::Mailer.singleton_class.prepend(Deliveries)
            return unless defined?(::ActionMailer)

            require "mail"
            Compatibility.add(Cybertrain::MailMessage, MessageMethods)
          end

          # A mail the application delivered in this test, in Rails' list.
          def deliver(message)
            return unless defined?(::ActionMailer::Base)

            mail = mail_of(message)
            @delivered << mail
            ::ActionMailer::Base.deliveries << mail
          end

          # After each example: what deliver added.
          def clear
            return if @delivered.blank?

            ::ActionMailer::Base.deliveries.reject! { |mail| @delivered.any? { |own| own.equal?(mail) } }
            @delivered.clear
          end

          # A job class of the application.
          def job?(klass) = klass.is_a?(Class) && Cybertrain.const_defined?(:Job) && klass < Cybertrain::Job::Base

          # A mailer of the application, a class or a module of its own.
          def mailer?(mailer) = Cybertrain.const_defined?(:Mailer) && RSpec.moved?(mailer)

          # The jobs waiting to run: [id, kind, payload, run_at], oldest first.
          def queued
            return [] unless Cybertrain::Test::Jobs.table?

            sql = "SELECT id, kind, payload, run_at FROM cybertrain_jobs WHERE state = 'queued' ORDER BY id"
            Cybertrain::DB.with { |connection| connection.execute(sql) }.map do |row|
              { id: row["id"].to_i, kind: row["kind"].to_s, args: JSON.parse(row["payload"].to_s), at: row["run_at"].to_i }
            end
          end

          # The message as Action Mailer would have made it.
          def mail_of(message)
            mail = ::Mail.new(from: message.mail_from, to: addresses(message.mail_to), subject: message.mail_subject)
            mail.cc = addresses(message.mail_cc) unless message.mail_cc.empty?
            mail.bcc = addresses(message.mail_bcc) unless message.mail_bcc.empty?
            mail.reply_to = addresses(message.mail_reply_to) unless message.mail_reply_to.empty?
            message.mail_attachments.each do |file|
              mail.attachments[file.attachment_filename] = { mime_type: file.attachment_mime_type, content: file.attachment_content }
            end
            fill_body(mail, message.mail_body, message.mail_html)
            mail.charset = "UTF-8"
            mail
          end

          private

          def fill_body(mail, text, html)
            if html.empty? && mail.attachments.empty?
              mail.body = text
            elsif text.empty? && mail.attachments.empty?
              mail.content_type = "text/html; charset=UTF-8"
              mail.body = html
            else
              mail.text_part = part("text/plain", text) unless text.empty?
              mail.html_part = part("text/html", html) unless html.empty?
            end
          end

          def part(type, body)
            ::Mail::Part.new.tap do |made|
              made.content_type = "#{type}; charset=UTF-8"
              made.body = body
            end
          end

          def addresses(text) = text.split(",").map(&:strip)
        end

        # What a mailer spec reads of the mail an action answers
        # (NoticeMailer.sold(address).subject), for specs as Compatibility's.
        module MessageMethods
          %i[subject to from cc bcc reply_to body text_part html_part attachments parts multipart? encoded].each do |name|
            define_method(name) { MailAndJobs.mail_of(self).public_send(name) }
          end
        end

        # have_enqueued_job and have_enqueued_mail over cybertrain's queue.
        class HaveEnqueued
          include ::RSpec::Matchers::Composable

          def initialize(what, block_form:)
            @what = what
            @block_form = block_form
            @comparison = :exactly
            @count = nil
            @checks = []
          end

          # Narrows to the jobs the block accepts; text is for the messages.
          def only(text, &check)
            @checks << [text, check]
            self
          end

          def exactly(count) = expect_count(:exactly, count)
          def at_least(count) = expect_count(:at_least, count)
          def at_most(count) = expect_count(:at_most, count)
          def times = self
          def once = exactly(:once)
          def twice = exactly(:twice)
          def thrice = exactly(:thrice)

          # Cybertrain's jobs take one Hash, kept as JSON. Matchers may
          # stand for its values, or for all of it.
          def with(*args, **options, &block)
            args << options unless options.empty?
            only("with #{args.map(&:inspect).join(", ")}") do |job|
              given = job[:args].with_indifferent_access
              found = args.empty? || (args.size == 1 && same_args?(args[0], given))
              block&.call(given) if found
              found
            end
          end

          def at(time)
            return only("at no time") { |job| job[:at] <= Cybertrain::Clock.now.to_i } if time == :no_wait

            only("at #{time}") { |job| time.respond_to?(:matches?) ? time.matches?(Time.at(job[:at])) : job[:at] == time.to_i }
          end

          def on_queue(_name) = RSpec.not_supported("on_queue", "cybertrain's jobs have no queues")
          def at_priority(_priority) = RSpec.not_supported("at_priority", "cybertrain's jobs have no priorities")

          def matches?(actual) = run(actual) && counted?(@count || 1, @count ? @comparison : :at_least)
          def does_not_match?(actual) = run(actual) && !counted?(@count || 1, @count ? @comparison : :at_least)

          def supports_block_expectations? = @block_form
          def supports_value_expectations? = !@block_form

          def failure_message = "expected to enqueue #{expected}, but enqueued #{found}"
          def failure_message_when_negated = "expected not to enqueue #{expected}, but enqueued #{found}"
          def description = "enqueue #{expected}"

          private

          def expect_count(comparison, count)
            @comparison = comparison
            @count = { once: 1, twice: 2, thrice: 3 }.fetch(count) { Integer(count) }
            self
          end

          def run(actual)
            before = @block_form ? MailAndJobs.queued.map { |job| job[:id] } : []
            actual.call if @block_form
            @queued = MailAndJobs.queued.reject { |job| before.include?(job[:id]) }
            @matching = @queued.select { |job| @checks.all? { |_, check| check.call(job) } }
            true
          end

          def counted?(count, comparison)
            case comparison
            when :exactly then @matching.size == count
            when :at_least then @matching.size >= count
            else @matching.size <= count
            end
          end

          def same_args?(expected, given)
            return values_match?(expected, given) unless expected.is_a?(Hash)

            expected = expected.transform_keys(&:to_s)
            expected.keys.sort == given.keys.sort && expected.all? { |name, value| same_value?(value, given[name]) }
          end

          def same_value?(expected, given)
            values_match?(expected, given) || (!expected.respond_to?(:matches?) && JSON.parse([expected].to_json)[0] == given)
          end

          def expected
            count = @count ? "#{@comparison.to_s.tr("_", " ")} #{@count} " : ""
            [count + @what, *@checks.filter_map(&:first)].join(" ").strip
          end

          def found
            return "none" if @queued.empty?

            @queued.map { |job| "#{job[:kind]} with #{job[:args].except("html", "body").inspect}" }.join(", ")
          end
        end

        # In every group, before rspec-rails' own.
        module Matchers
          def have_enqueued_job(job = nil) = MailAndJobs.job?(job) ? enqueued_job(job, true) : super
          def enqueue_job(job = nil) = MailAndJobs.job?(job) ? enqueued_job(job, true) : super

          # Which queue is known when the matcher gets the class:
          # expect(SomeJob).to have_been_enqueued.
          def have_been_enqueued
            HaveBeenEnqueued.new { |job| MailAndJobs.job?(job) ? enqueued_job(job, false) : super() }
          end

          def have_enqueued_mail(mailer = nil, action = nil)
            MailAndJobs.mailer?(mailer) ? enqueued_mail(mailer, action) : super
          end
          alias have_enqueued_email have_enqueued_mail
          alias enqueue_mail have_enqueued_mail
          alias enqueue_email have_enqueued_mail

          def have_performed_job(job = nil) = MailAndJobs.job?(job) ? no_performed_jobs : super
          def perform_job(job = nil) = MailAndJobs.job?(job) ? no_performed_jobs : super

          # Runs the application's jobs as well as Active Job's: with a
          # block, those it enqueues; without one, all that wait. A job that
          # raises fails the example.
          def perform_enqueued_jobs(only: nil, **options, &block)
            ours = Array(only).select { |job| MailAndJobs.job?(job) }
            theirs = Array(only) - ours
            floor = block && queue? ? Cybertrain::Test::Jobs.max_id : 0
            result = perform_rails_jobs(theirs.empty? && only ? ours : only, options, &block)
            return result if !queue? || (only && ours.empty?)

            kinds = only ? ours.map(&:job_kind) : [""]
            kinds.each { |kind| Cybertrain::Test::Jobs.perform_after(floor, kind, "perform_enqueued_jobs") }
            result
          end

          private

          def queue? = Cybertrain.const_defined?(:Job)

          def perform_rails_jobs(only, options, &block)
            return block&.call unless defined?(::ActiveJob::TestHelper) && is_a?(::ActiveJob::TestHelper)

            ::ActiveJob::TestHelper.instance_method(:perform_enqueued_jobs).bind_call(self, only: only, **options, &block)
          end

          def enqueued_job(job, block_form)
            HaveEnqueued.new(job.name, block_form: block_form).only(nil) { |queued| queued[:kind] == job.job_kind }
          end

          def enqueued_mail(mailer, action)
            unless mailer.is_a?(Class) && mailer < Cybertrain::Mailer::Base
              RSpec.not_supported("have_enqueued_mail(#{mailer})",
                                  "it builds Cybertrain::MailMessage itself, so its queued mail does not name it; " \
                                  "use perform_enqueued_jobs and ActionMailer::Base.deliveries")
            end

            EnqueuedMail.new([mailer.name, action].compact.join("."), block_form: true).only(nil) do |job|
              job[:kind] == MAIL_KIND && job[:args]["mailer"] == mailer.name && (action.nil? || job[:args]["action"] == action.to_s)
            end
          end

          def no_performed_jobs
            RSpec.not_supported("have_performed_job of a cybertrain job",
                                "run it in perform_enqueued_jobs and check what it did")
          end
        end

        # expect(job).to have_been_enqueued: what is chained goes to the
        # matcher the block answers for the job.
        class HaveBeenEnqueued
          include ::RSpec::Matchers::Composable

          def initialize(&matcher)
            @for_job = matcher
            @chain = []
          end

          %i[with exactly at_least at_most times once twice thrice at on_queue at_priority].each do |name|
            define_method(name) do |*args, **options, &block|
              @chain << [name, args, options, block]
              self
            end
          end

          def matches?(job) = matcher(job).matches?(job)
          def does_not_match?(job) = matcher(job).does_not_match?(job)
          def failure_message = @matcher.failure_message
          def failure_message_when_negated = @matcher.failure_message_when_negated

          private

          def matcher(job)
            @matcher = @chain.reduce(@for_job.call(job)) do |made, (name, args, options, block)|
              made.public_send(name, *args, **options, &block)
            end
          end
        end

        # The queue holds the finished mail, not the mailer's arguments.
        class EnqueuedMail < HaveEnqueued
          def with(*, **)
            RSpec.not_supported("have_enqueued_mail(...).with", "the queued mail does not keep the mailer's arguments; " \
                                                                "use perform_enqueued_jobs and ActionMailer::Base.deliveries")
          end
        end
      end
    end
  end
end
