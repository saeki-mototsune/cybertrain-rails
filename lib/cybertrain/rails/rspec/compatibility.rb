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

        # What ActiveModel::Errors has beyond the framework's: a Proc for the
        # type or the message, and [] for an attribute without an error.
        module ErrorMethods
          def add(attr, type = :invalid, options = {})
            message = type.is_a?(Hash) ? type[:message] : options[:message]
            return FRAMEWORK unless type.respond_to?(:call) || message.respond_to?(:call)

            return add(attr, type.call(@record, options), options) if type.respond_to?(:call)

            options = type if type.is_a?(Hash)
            type = :invalid if type.is_a?(Hash)
            add(attr, type, options.merge(message: called__spec(attr, message, options)))
          end

          def generate_message(attr, type = :invalid, options = {})
            message = options[:message]
            return FRAMEWORK unless message.respond_to?(:call)

            generate_message(attr, type, options.merge(message: called__spec(attr, message, options)))
          end

          def messages = to_hash.tap { |all| all.default = [].freeze }
          def details = group_by_attribute.transform_values { |list| list.map(&:details) }.tap { |all| all.default = [].freeze }

          private

          def called__spec(attr, message, options)
            names = { attribute: CybertrainI18n.human_attribute_name(model_key, attr.to_s), model: CybertrainI18n.human_model_name(model_key) }
            message.call(@record, names.merge(options.except(:message)))
          end
        end

        # Of an Array, over the records. Not to_ary, which Ruby asks for by
        # itself, in the application's code too.
        module RelationMethods
          def to_set = to_a.to_set
          def [](*) = to_a[*]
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
