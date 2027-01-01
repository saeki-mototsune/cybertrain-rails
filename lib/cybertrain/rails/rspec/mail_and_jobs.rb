module Cybertrain
  module Rails
    module RSpec
      # Mail and jobs of the cybertrain application under the names Rails'
      # specs use: ActionMailer::Base.deliveries, have_enqueued_job,
      # have_enqueued_mail, perform_enqueued_jobs, and the assertions of
      # ActiveJob::TestHelper and ActionMailer::TestHelper (JobAssertions).
      # What names a job class or mailer of Rails goes to rspec-rails' and
      # Active Job's as before; what names none looks at both queues, or
      # `not_to have_enqueued_job` would pass over the application's jobs.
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
            @performed = []
            JobAssertions.install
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

          # After each example: what deliver added, and what ran.
          def clear
            @performed.clear
            return if @delivered.blank?

            ::ActionMailer::Base.deliveries.reject! { |mail| @delivered.any? { |own| own.equal?(mail) } }
            @delivered.clear
          end

          # Whether Active Job is there, with rspec-rails' matchers for it.
          def rails_jobs? = defined?(::ActiveJob::Base) ? true : false

          # A job class of the application.
          def job?(klass) = klass.is_a?(Class) && Cybertrain.const_defined?(:Job) && klass < Cybertrain::Job::Base

          # A mailer of the application, a class or a module of its own.
          def mailer?(mailer) = Cybertrain.const_defined?(:Mailer) && RSpec.moved?(mailer)

          # The jobs waiting to run: [id, kind, payload, run_at], oldest first.
          def queued = jobs("state = 'queued'")

          # What perform_later was given, as a list: a job class keeps it in
          # Active Job's format. Mail, and every job of a cybertrain before
          # 0.8, has one Hash, by its names; a handler of its own, any JSON.
          def arguments(job)
            return job[:args] if job[:rails]
            return [job[:args]] unless job_class?(job)

            Cybertrain::Job::Arguments.load_payload(job[:payload], true)
          end

          # Whether a job class queued it, and not Job.enqueue or a mailer.
          def job_class?(job) = job[:args].is_a?(Hash) && job[:args].key?("job_class")

          # Those perform_enqueued_jobs ran in this example.
          attr_reader :performed

          # The id of the newest job, 0 when there is none.
          def last_id = queue? ? Cybertrain::Test::Jobs.max_id : 0

          # Of the jobs, those Active Job's only:, except: and queue: ask for.
          # A mail is the job ActionMailer::MailDeliveryJob.
          def chosen(jobs, only: nil, except: nil, queue: nil)
            return jobs if jobs.empty?

            if [only, except].any? { |filter| filter.is_a?(Proc) && !filter.is_a?(JobAssertions::Mails) }
              RSpec.not_supported("only: or except: with a Proc", "it takes Active Job's jobs; name the classes")
            end
            jobs = jobs.select { |job| kinds(only).include?(job[:kind]) } if only
            jobs = jobs.reject { |job| kinds(except).include?(job[:kind]) } if except
            RSpec.not_supported("queue:", "cybertrain's jobs have no queues") if queue && jobs.any?
            jobs
          end

          # Runs the jobs newer than the id floor, and those they enqueue.
          def perform(floor, only: nil, except: nil, queue: nil, at: nil)
            waiting = -> { chosen(queued.select { |job| job[:id] > floor }, only: only, except: except, queue: queue) }
            return if waiting.call.empty?

            RSpec.not_supported("perform_enqueued_jobs with at:", "all that wait are run") if at
            ran = finished
            begin
              if only || except
                nil while waiting.call.map { |job| job[:kind] }.uniq.sum { |kind| run_after(floor, kind) }.positive?
              else
                run_after(floor, "")
              end
            ensure
              @performed.concat(finished.reject { |job| ran.include?(job) })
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

          # Nothing is queued before the application is booted, and looking
          # would boot it.
          def queue? = InProcess.booted? && Cybertrain.const_defined?(:Job) && Cybertrain::Test::Jobs.table?

          def finished = jobs("state <> 'queued'")

          def jobs(condition)
            return [] unless queue?

            sql = "SELECT id, kind, payload, run_at FROM cybertrain_jobs WHERE #{condition} ORDER BY id"
            Cybertrain::DB.with { |connection| connection.execute(sql) }.map do |row|
              payload = row["payload"].to_s
              { id: row["id"].to_i, kind: row["kind"].to_s, args: parsed(payload), payload: payload, at: row["run_at"].to_i }
            end
          end

          # Job.enqueue takes any text, JSON or not.
          def parsed(payload)
            JSON.parse(payload)
          rescue JSON::ParserError
            payload
          end

          def run_after(floor, kind) = Cybertrain::Test::Jobs.perform_after(floor, kind, "perform_enqueued_jobs")

          def kinds(filter)
            return [MAIL_KIND] if filter.is_a?(JobAssertions::Mails)

            Array(filter).filter_map do |klass|
              next klass.job_kind if job?(klass)

              MAIL_KIND if defined?(::ActionMailer::MailDeliveryJob) && klass.is_a?(Class) && klass <= ::ActionMailer::MailDeliveryJob
            end
          end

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

          # Matchers may stand for an argument, or for a value of a Hash,
          # whose names may be given as Symbols or as Strings.
          def with(*args, **options, &block)
            args << options unless options.empty?
            only("with #{args.map(&:inspect).join(", ")}") do |job|
              given = MailAndJobs.arguments(job).map { |value| value.is_a?(Hash) ? value.with_indifferent_access : value }
              found = args.empty? || (args.size == given.size && args.zip(given).all? { |one, other| same_args?(one, other) })
              block&.call(*given) if found
              found
            end
          end

          def at(time)
            return only("at no time") { |job| job[:at] <= Cybertrain::Clock.now.to_i } if time == :no_wait

            only("at #{time}") { |job| time.respond_to?(:matches?) ? time.matches?(Time.at(job[:at])) : job[:at] == time.to_i }
          end

          def on_queue(_name) = RSpec.not_supported("on_queue", "cybertrain's jobs have no queues")
          def at_priority(_priority) = RSpec.not_supported("at_priority", "cybertrain's jobs have no priorities")

          # Exactly one unless told; negated, none at all, whatever count
          # was asked for. As rspec-rails'.
          def matches?(actual) = run(actual) && counted?(@count || 1, @comparison)

          def does_not_match?(actual)
            @count = nil
            run(actual) && !counted?(1, :at_least)
          end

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
            before = @block_form ? waiting.map { |job| job[:id] } : []
            actual.call if @block_form
            @queued = waiting.reject { |job| before.include?(job[:id]) }
            @matching = @queued.select { |job| @checks.all? { |_, check| check.call(job) } }
            true
          end

          def waiting = MailAndJobs.queued

          def counted?(count, comparison)
            case comparison
            when :exactly then @matching.size == count
            when :at_least then @matching.size >= count
            else @matching.size <= count
            end
          end

          def same_args?(expected, given)
            return values_match?(expected, given) unless expected.is_a?(Hash) && given.is_a?(Hash)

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

            @queued.map { |job| "#{job[:kind]} with #{shown(job)}" }.join(", ")
          end

          def shown(job)
            return job[:args].inspect if job[:rails]
            return Cybertrain::Job::Arguments.shown(job[:payload]) if MailAndJobs.job_class?(job)

            (job[:args].is_a?(Hash) ? job[:args].except("html", "body") : job[:args]).inspect
          end
        end

        # The queue holds the finished mail, not the mailer's arguments.
        module MailWithoutArguments
          def with(*, **)
            RSpec.not_supported("have_enqueued_mail(...).with", "the queued mail does not keep the mailer's arguments; " \
                                                                "use perform_enqueued_jobs and ActionMailer::Base.deliveries")
          end
        end

        class EnqueuedMail < HaveEnqueued
          include MailWithoutArguments
        end

        # Without a class: the application's jobs and Active Job's. The
        # latter are for rspec-rails' matcher to choose, which is given all
        # that is chained.
        class EitherQueue < HaveEnqueued
          def initialize(what, rails)
            super(what, block_form: true)
            @rails = rails
            @rails_only = []
            @given = nil
          end

          def only(text, &check)
            super(text) { |job| job[:rails] || check.call(job) }
          end

          def with(*args, **options, &block)
            @given = block
            @rails.with(*args, *(options unless options.empty?))
            super
          end

          def at(time)
            @rails.at(time)
            super
          end

          def on_queue(name) = rails_only(:on_queue, name)
          def at_priority(priority) = rails_only(:at_priority, priority)

          private

          def rails_only(chained, value)
            @rails.public_send(chained, value)
            @rails_only << chained
            @checks << ["#{chained} #{value}", ->(_) { true }]
            self
          end

          def run(actual)
            super
            ours = @queued.reject { |job| job[:rails] }
            HaveEnqueued.instance_method(@rails_only.first).bind_call(self, nil) if @rails_only.any? && ours.any?
            @matching.select! { |job| !job[:rails] || @rails.send(:matches_constraints?, job[:rails]) }
            @matching.each { |job| @given.call(*job[:args]) if job[:rails] } if @given
            true
          end

          def waiting
            adapter = ::ActiveJob::Base.queue_adapter
            unless adapter.respond_to?(:enqueued_jobs)
              raise NotSupported, "#{@what} without a class looks at Active Job's queue too, which only its test adapter " \
                                  "keeps: set config.active_job.queue_adapter = :test"
            end

            super + adapter.enqueued_jobs.map do |payload|
              { id: payload["job_id"], kind: payload[:job].name, args: @rails.send(:deserialize_arguments, payload), rails: payload }
            end
          end
        end

        class EitherMail < EitherQueue
          include MailWithoutArguments
        end

        # In every group, before rspec-rails' own.
        module Matchers
          def have_enqueued_job(job = nil)
            return enqueued_job(job, true) if MailAndJobs.job?(job)

            job.nil? && MailAndJobs.rails_jobs? ? EitherQueue.new("a job", super) : super
          end
          alias enqueue_job have_enqueued_job

          # Which queue is known when the matcher gets the class:
          # expect(SomeJob).to have_been_enqueued.
          def have_been_enqueued
            OfTheJob.new { |job| MailAndJobs.job?(job) ? enqueued_job(job, false) : super() }
          end

          def have_enqueued_mail(mailer = nil, action = nil)
            return enqueued_mail(mailer, action) if MailAndJobs.mailer?(mailer)
            return super unless mailer.nil? && MailAndJobs.rails_jobs?

            EitherMail.new("a mail", super).only(nil) { |job| job[:kind] == MAIL_KIND }
          end
          alias have_enqueued_email have_enqueued_mail
          alias enqueue_mail have_enqueued_mail
          alias enqueue_email have_enqueued_mail

          def have_performed_job(job = nil)
            return no_performed_jobs if MailAndJobs.job?(job)

            job.nil? ? OfTheRailsJobs.new { super } : super
          end
          alias perform_job have_performed_job

          def have_been_performed
            OfTheJob.new { |job| MailAndJobs.job?(job) ? no_performed_jobs : super() }
          end

          # In a group without ActiveJob::TestHelper, whose own runs the
          # application's jobs too (JobAssertions).
          def perform_enqueued_jobs(only: nil, except: nil, queue: nil, at: nil, &block)
            return super if defined?(::ActiveJob::TestHelper) && is_a?(::ActiveJob::TestHelper)

            floor = block ? MailAndJobs.last_id : 0
            result = block&.call
            MailAndJobs.perform(floor, only: only, except: except, queue: queue, at: at)
            result
          end

          private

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

        # A matcher that is made once it is known what it is for (the job of
        # expect(job).to have_been_enqueued), with what was chained.
        class OfTheJob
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

          def matches?(actual) = matcher(actual).matches?(actual)

          def does_not_match?(actual)
            made = matcher(actual)
            made.respond_to?(:does_not_match?) ? made.does_not_match?(actual) : !made.matches?(actual)
          end

          def failure_message = @matcher.failure_message
          def failure_message_when_negated = @matcher.failure_message_when_negated

          private

          def matcher(actual)
            @matcher = @chain.reduce(@for_job.call(actual)) do |made, (name, args, options, block)|
              made.public_send(name, *args, **options, &block)
            end
          end
        end

        # have_performed_job without a class, which knows Active Job's alone:
        # an error when one of the application's ran in the block.
        class OfTheRailsJobs < OfTheJob
          def matches?(actual) = rails_alone { super }
          def does_not_match?(actual) = rails_alone { super }
          def supports_block_expectations? = true

          private

          def rails_alone
            before = MailAndJobs.performed.size
            answer = yield
            return answer if MailAndJobs.performed.size == before

            RSpec.not_supported("have_performed_job without a class, when a job of the application's ran",
                                "name the class of Rails' job, or check what the job did")
          end
        end
      end
    end
  end
end

require "cybertrain/rails/rspec/job_assertions"
