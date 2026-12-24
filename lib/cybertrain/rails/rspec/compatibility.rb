module Cybertrain
  module Rails
    module RSpec
      # What existing specs ask of a model, a relation or its errors that
      # Active Record has and Cybertrain does not. For specs only: called
      # from the application's or the framework's own code, each is the
      # NoMethodError (or the framework's own answer) it is in the compiled
      # program, so no spec passes on code that would not compile.
      module Compatibility
        # Rails' errors by the framework's, for raise_error alone: `rescue
        # ActiveRecord::RecordNotFound` never takes the framework's.
        ERRORS = {
          "ActiveRecord::RecordNotFound" => "Cybertrain::RecordNotFound",
          "ActiveRecord::RecordInvalid" => "Cybertrain::RecordInvalid",
          "ActiveRecord::StaleObjectError" => "Cybertrain::StaleObjectError",
          "ActiveRecord::StatementInvalid" => "Cybertrain::DB::Error",
          "ActiveRecord::RecordNotUnique" => "Cybertrain::DB::UniqueViolation",
          "ActiveRecord::InvalidForeignKey" => "Cybertrain::DB::ForeignKeyViolation",
          "ActiveModel::MissingAttributeError" => "Cybertrain::MissingAttributeError",
          "ActiveModel::StrictValidationFailed" => "Cybertrain::StrictValidationFailed",
          "ActionController::ParameterMissing" => "Cybertrain::Params::ParameterMissing"
        }.freeze

        FRAMEWORK = Object.new.freeze
        private_constant :FRAMEWORK

        class << self
          def install
            return if @installed

            @installed = true
            add(Cybertrain::Errors, ErrorMethods)
            add(Cybertrain::Relation, RelationMethods)
            add(Cybertrain::Model, RecordMethods)
            add(Cybertrain::Model.singleton_class, ModelMethods)
            add(Cybertrain::RelationDelegation, DelegatedMethods)
            Cybertrain::Errors.prepend(ErrorTypes)
            Cybertrain::Model.prepend(ErrorsOfRecord)
            Cybertrain::Validator.prepend(ValidatorTypes)
            ::RSpec::Matchers::BuiltIn::RaiseError.prepend(RaiseError)
          end

          # The framework's error that stands for Rails' in a spec.
          def counterpart(expected)
            name = expected.is_a?(Class) && ERRORS[expected.name]
            name && Object.const_defined?(name) ? Object.const_get(name) : nil
          end

          # The error, in the words of the Ruby that runs.
          def no_method!(receiver, name, args)
            what = if RUBY_VERSION < "3.3" then receiver.is_a?(Module) ? "#{receiver}:Class" : receiver.to_s
                   elsif receiver.is_a?(Module) then "class #{receiver}"
                   else "an instance of #{receiver.class}"
                   end
            message = "undefined method #{RUBY_VERSION < "3.4" ? "`" : "'"}#{name}' for #{what}"
            raise NoMethodError.new(message, name, args, receiver: receiver)
          end

          # For FactoryBot and shoulda-matchers, which the application may
          # require after this file: called before the first example.
          def install_for_gems
            return if @gems

            @gems = true
            if defined?(::FactoryBot::Strategy::Stub)
              replace(::FactoryBot::Strategy::Stub, :stub_database_interaction_on_result, StubbedId)
            end
            return unless defined?(::Shoulda::Matchers::ActiveRecord)

            matchers = ::Shoulda::Matchers::ActiveRecord::AssociationMatchers
            replace(matchers::RequiredMatcher, :submatcher_passes?, RequiredParent)
            replace(matchers::OptionalMatcher, :submatcher_passes?, OptionalParent)
          end

          # Prepends methods to a gem's class, whose private method name is
          # one of them. Were it gone, the gem's own answer would stand, and
          # belong_to(:article).optional pass on any parent.
          def replace(owner, name, methods)
            unless owner.method_defined?(name) || owner.private_method_defined?(name)
              raise InProcess::Error, "#{owner} has no #{name}: cybertrain-rails does not know this version of the gem, and " \
                                      "its answers about cybertrain models would be wrong. Use the version before it, " \
                                      "or a newer cybertrain-rails"
            end
            owner.prepend(methods)
          end

          # Gives target methods' instance methods, each of which looks at
          # its caller first; the private ones are helpers. One that answers
          # FRAMEWORK leaves the call to the framework's own.
          def add(target, methods)
            guarded = Module.new do
              methods.instance_methods(false).each do |name|
                there = target.method_defined?(name) || target.private_method_defined?(name)
                body = methods.instance_method(name)
                define_method(name) do |*args, **options, &block|
                  unless InProcess.moved_code?(caller_locations(1, 1).first)
                    answer = body.bind_call(self, *args, **options, &block)
                    next answer unless FRAMEWORK.equal?(answer)
                  end
                  next super(*args, **options, &block) if there

                  Compatibility.no_method!(self, name, args)
                end
              end
              methods.private_instance_methods(false).each { |name| private define_method(name, methods.instance_method(name)) }
            end
            target.prepend(guarded)
          end
        end

        # The error type behind each message, as ActiveModel::Error has it:
        # the framework keeps the text only.
        module ErrorTypes
          attr_accessor :adding_type

          attr_accessor :record

          # errors.add(:title, :blank) too, from a spec. The application's
          # code has the framework's own method, which takes a text.
          def add(attr, *rest, **options)
            type = rest.first
            if InProcess.moved_code?(caller_locations(1, 1).first)
              if type.is_a?(Symbol)
                raise InProcess::Error, "errors.add(#{attr.inspect}, #{type.inspect}) in the cybertrain application: the " \
                                        "framework's errors.add takes the message's text, a String, not a type"
              end
              return super.tap { types_of(attr) << (adding_type || { error: type }) }
            end

            type = :invalid if type.nil?
            type = type.call(record, options) if type.respond_to?(:call)
            super(attr, type.is_a?(Symbol) ? message_text(attr, type, options) : type)
            types_of(attr) << { error: type }.merge(options.except(:message))
            nil
          end

          def clear
            @types = nil
            super
          end

          def replace_messages__cast(attr, message)
            types_of(attr).replace([{ error: message }])
            super
          end

          # In the order of the attribute's messages.
          def types_of(attr) = (@types ||= {})[attr.to_sym] ||= []

          # The message of a type, or what message: has in its place: a
          # text, another type, or a Proc given the record and the options.
          def message_text(attr, type, options)
            message = options[:message]
            options = options.except(:message)
            if message.respond_to?(:call)
              names = { attribute: CybertrainI18n.human_attribute_name(model_key, attr.to_s), model: CybertrainI18n.human_model_name(model_key) }
              message = message.call(record, names.merge(options))
            end
            return CybertrainI18n.interpolate_vars(message, CybertrainI18n.interpolation_vars(options)) if message.is_a?(String)

            CybertrainI18n.error_message(model_key, attr, message || type, options)
          end

          # nil when the application's locales have no such message.
          def type_text(attr, type, options)
            CybertrainI18n.error_message(model_key, attr, type, options)
          rescue CybertrainI18n::MissingTranslationData
            nil
          end
        end

        # Which record the errors are of, for a message that is a Proc.
        module ErrorsOfRecord
          def errors = super.tap { |errors| errors.record = self }
        end

        # Which rule adds a message, with the options Rails' own gives it.
        module ValidatorTypes
          WITH_VALUE = %i[inclusion exclusion format numericality uniqueness comparison].freeze

          def add_message_on(record, target, type, options)
            details = { error: type }.merge(options.except(:count_text))
            details[:count] = numeric(options[:count_text]) if options.key?(:count_text)
            details[:value] = record.read_attribute(attr) if WITH_VALUE.include?(kind)
            record.errors.adding_type = details
            super
          ensure
            record.errors.adding_type = nil
          end

          private

          def numeric(text) = Integer(text, exception: false) || Float(text, exception: false) || text
        end

        # One message, as ActiveModel::Error reads.
        Error = Struct.new(:attribute, :type, :message, :full_message, :options)

        # From a spec, as ActiveModel::Errors' (the message of a type is
        # looked up when the application added a text of its own).
        module ErrorMethods
          def added?(attr, type = :invalid, options = {})
            return self[attr.to_sym].include?(type.to_s) unless type.is_a?(Symbol)

            types_of(attr).any? do |details|
              next details[:error] == type_text(attr, type, options) if details[:error].is_a?(String)

              details == { error: type }.merge(options.except(:message, :if, :unless, :on))
            end
          end

          def of_kind?(attr, type = :invalid)
            return self[attr.to_sym].include?(type.to_s) unless type.is_a?(Symbol)

            types_of(attr).any? { |details| details[:error] == type || details[:error] == type_text(attr, type, {}) }
          end

          def messages = keys.to_h { |name| [name, self[name].dup] }.tap { |all| all.default = [].freeze }
          def to_hash(full_messages = false)
            full_messages ? keys.to_h { |name| [name, full_messages_for(name)] } : messages
          end

          def details
            keys.to_h { |name| [name, types_of(name).map(&:dup)] }.tap { |all| all.default = [].freeze }
          end

          def full_messages_for(attr)
            self[attr.to_sym].map { |text| CybertrainI18n.full_message(model_key, attr.to_sym, text) }
          end

          def objects
            keys.flat_map do |name|
              self[name].zip(types_of(name), full_messages_for(name)).map do |text, details, full|
                Error.new(name, details[:error], text, full, details.except(:error))
              end
            end
          end
          alias to_a objects

          # The framework yields the attribute and the message.
          def each(&block)
            return objects.each if block.nil?

            block.arity == 2 ? objects.each { |error| yield error.attribute, error.message } : objects.each(&block)
          end

          def map(&) = objects.map(&)
          def any?(&) = objects.any?(&)
          def first = objects.first

          def where(attr, type = nil)
            objects.select { |error| error.attribute == attr.to_sym && (type.nil? || of_kind?(attr, type) && error.type == type) }
          end

          def generate_message(attr, type = :invalid, options = {})
            message_text(attr.to_sym, type, options.except(:value, :model, :attribute))
          end

          def include?(attr) = self[attr.to_sym].any?
          def has_key?(attr) = include?(attr)
          def size = count
          def attribute_names = keys
        end

        module RelationMethods
          # Of an Array, over the records. Not to_ary, which Ruby asks for by
          # itself, in the application's code too.
          LIST = %i[map collect flat_map filter_map each_with_index each_with_object each_slice sort sort_by group_by
                    index_by index_with partition reduce inject min_by max_by zip detect find_all reject to_set
                    any? none? one? many? include? member? exclude? length [] take second third second_to_last
                    entries values_at sample].freeze
          LIST.each do |name|
            define_method(name) { |*args, &block| to_a.public_send(name, *args, &block) }
          end

          def take(limit = nil) = limit ? to_a.first(limit) : to_a.first
          # Article.exists?(3), Article.exists?(title: "One").
          def exists?(*given)
            return FRAMEWORK if given.empty?

            case (condition = given.first)
            when false then false
            when nil, true then exists?
            when Hash then where(condition).exists?
            when Integer, String then where(id: condition.to_i).exists?
            else raise ArgumentError, "exists? takes an id or a Hash of conditions, not #{condition.inspect}"
            end
          end

          def first! = first || none!
          def last! = last || none!

          # Article.recent == [article]; the framework compares relations as
          # any objects.
          def ==(other) = other.is_a?(Array) ? to_a == other : equal?(other)

          # One column too, which the framework reads with pluck_str,
          # pluck_int and pluck_float.
          def pluck(*columns)
            return FRAMEWORK unless columns.one? && record_column_names.include?(columns[0].to_s)

            to_a.map { |record| record.public_send(columns[0]) }
          end

          private

          def none! = raise(Cybertrain::RecordNotFound, "Couldn't find #{record_class_name}")
        end

        # What a model passes on to all: Article.pluck(:title).
        module DelegatedMethods
          %i[pluck take second third second_to_last first! last! many? none? sample exists?].each do |name|
            define_method(name) { |*args, &block| all.public_send(name, *args, &block) }
          end
        end

        module RecordMethods
          # A new record with the same values, as Active Record's, for `copy =
          # article.dup` in a uniqueness spec; the framework's is Ruby's, still
          # the same row.
          def dup
            copy = self.class.new
            (self.class.column_names - %w[id created_at updated_at]).each do |name|
              copy.write_attribute(name.to_sym, read_attribute(name.to_sym))
            end
            own = instance_variables - copy.instance_variables
            own.each { |name| copy.instance_variable_set(name, instance_variable_get(name)) }
            copy
          end

          def update!(attributes)
            assign_attributes(attributes)
            save!
          end

          def [](name) = read_attribute(name.to_sym)
          def []=(name, value)
            write_attribute(name.to_sym, value)
          end

          def validate = valid?
          def attribute_names = self.class.column_names
          def has_attribute?(name) = attribute_names.include?(name.to_s)
        end

        # One of the model's associations, as far as specs and
        # shoulda-matchers ask.
        class Reflection
          attr_reader :macro, :name, :options, :active_record

          def initialize(model, name, macro, options)
            @active_record = model
            @name = name
            @macro = macro
            @options = options
          end

          def class_name = (options[:class_name] || inferred_class_name).to_s
          def klass = through? ? through_klass : Object.const_get(class_name)
          def polymorphic? = options[:polymorphic] == true
          def through? = !options[:through].nil?
          def through_reflection = through? ? active_record.reflect_on_association(options[:through]) : nil
          def collection? = macro == :has_many
          def belongs_to? = macro == :belongs_to
          def foreign_type = belongs_to? && polymorphic? ? "#{name}_type" : nil
          def type = options[:as] && "#{options[:as]}_type"
          def scope = nil
          def join_table = nil

          def foreign_key
            return options[:foreign_key].to_s if options[:foreign_key]
            return "#{name}_id" if belongs_to?

            "#{options[:as] || active_record.table_name.singularize}_id"
          end

          def check_validity! = klass && nil

          private

          def inferred_class_name = collection? ? name.to_s.classify : name.to_s.camelize

          def through_klass
            source = [options[:source], name, name.to_s.singularize].compact.map(&:to_sym)
            found = source.filter_map { |other| through_reflection.klass.reflect_on_association(other) }.first
            found ? found.klass : raise(NameError, "no source association for #{active_record}.#{name}")
          end
        end

        # A column, without what the schema alone knows (null, default,
        # limit).
        Column = Struct.new(:name, :type)

        module ModelMethods
          def reflect_on_association(name)
            macro, options = associations__spec[name.to_sym]
            macro && Reflection.new(self, name.to_sym, macro, options)
          end

          def reflect_on_all_associations(macro = nil)
            all = associations__spec.keys.map { |name| reflect_on_association(name) }
            macro ? all.select { |found| found.macro == macro } : all
          end

          # Rails' own validator objects, from the application's `validates`
          # lines: validators_on(:title).first.kind is :presence.
          def validators
            lineage__spec.flat_map { |model| InProcess::Declarations.validations(model) }.flat_map do |attributes, options|
              rules__spec(attributes, options)
            end
          end

          def validators_on(*names)
            wanted = names.map(&:to_sym)
            validators.select { |found| found.attributes.map(&:to_sym).intersect?(wanted) }
          end

          def primary_key = "id"

          def columns_hash
            relation = all
            column_names.to_h { |name| [name, Column.new(name, relation.column_type(name))] }
          end

          private

          def lineage__spec = ancestors.grep(Class).take_while { |model| model != Cybertrain::Model }.reverse

          # What is declared, and the readers gen writes from the schema's
          # foreign keys without a declaration.
          def associations__spec
            declared = lineage__spec.map { |model| InProcess::Declarations.associations(model) }.reduce({}, :merge)
            generated__spec.merge(declared)
          end

          def generated__spec
            methods = instance_methods.select { |name| generated_method__spec?(name) }
            methods.each_with_object({}) do |name, found|
              if methods.include?(:"#{name}=") && column_names.include?("#{name}_id") && !column_names.include?(name.to_s)
                found[name] = [:belongs_to, {}]
              elsif methods.include?(:"#{name}_preload!")
                # A has_one is always declared.
                found[name] = [:has_many, {}]
              end
            end
          end

          def generated_method__spec?(name)
            instance_method(name).source_location&.first.to_s.include?("/gen/models/")
          end

          def rules__spec(attributes, options)
            common = %i[if unless on allow_blank allow_nil strict]
            shared = options.slice(*common)
            options.except(*common, :message).filter_map do |rule, given|
              next unless given

              given = given.is_a?(Hash) ? given : { with: given }.reject { |_, value| value == true }
              given = { message: options[:message] }.merge(given) if options[:message]
              validator_class__spec(rule).new(attributes: attributes, class: self, **shared, **given)
            end
          end

          def validator_class__spec(rule)
            name = "#{rule.to_s.camelize}Validator"
            scopes = %w[ActiveRecord::Validations ActiveModel::Validations].filter_map(&:safe_constantize)
            scope = scopes.find { |found| found.const_defined?(name, false) }
            scope ? scope.const_get(name, false) : Object.const_get(name)
          end
        end

        # Prepended to FactoryBot's strategy.
        module StubbedId
          private

          def stub_database_interaction_on_result(record)
            record.write_attribute(:id, next_id(record)) if record.is_a?(Cybertrain::Model) && record.id.to_i.zero?
            super
          end
        end

        # Whether a record without this parent is refused, by its errors: the
        # framework puts "can't be blank" on the key (article_id), where Rails
        # has "must exist" on the association, which is what
        # shoulda-matchers looks for.
        module Parent
          private

          def refuses_no_parent?(record)
            key = record.class.reflect_on_association(attribute_name).foreign_key
            record.write_attribute(key.to_sym, nil)
            record.valid?
            record.errors.of_kind?(key, :blank) || record.errors.of_kind?(attribute_name, :blank)
          end
        end

        # Prepended to shoulda-matchers' part of belong_to(:article).required.
        module RequiredParent
          include Parent

          private

          def submatcher_passes?(record)
            record.is_a?(Cybertrain::Model) ? refuses_no_parent?(record) == required : super
          end
        end

        # And of belong_to(:article).optional.
        module OptionalParent
          include Parent

          private

          def submatcher_passes?(record)
            record.is_a?(Cybertrain::Model) ? refuses_no_parent?(record) != optional : super
          end
        end

        # In raise_error alone.
        module RaiseError
          private

          def values_match?(expected, actual)
            return true if super

            ours = Compatibility.counterpart(expected)
            !ours.nil? && actual.is_a?(ours)
          end
        end
      end
    end
  end
end
