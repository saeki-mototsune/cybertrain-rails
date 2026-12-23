module Cybertrain
  module Rails
    module InProcess
      # What each model of the application declares, kept while it is
      # loaded: `has_many :comments, dependent: :destroy` is read by `spin
      # run gen` as text, and does nothing when it runs. What
      # reflect_on_association and validators_on answer in a spec
      # (rspec/compatibility.rb) comes from here.
      module Declarations
        MACROS = %i[has_many has_one belongs_to].freeze

        @associations = Hash.new { |models, model| models[model] = {} }
        @validations = Hash.new { |models, model| models[model] = [] }

        class << self
          # Runs the block, which loads the framework and the application.
          # The macros are wrapped as soon as Cybertrain::Model exists,
          # before any model is read.
          def record
            Cybertrain.singleton_class.prepend(Watch)
            @watching = true
            yield
          ensure
            @watching = false
          end

          def watching? = @watching

          def add_association(model, macro, name, options)
            @associations[model.name][name.to_sym] = [macro, options]
          end

          # The arguments of a `validates` line: attributes, then options.
          def add_validation(model, args)
            names, options = args.partition { |arg| !arg.is_a?(Hash) }
            @validations[model.name] << [names.map(&:to_sym), options.reduce({}, :merge).transform_keys(&:to_sym)]
          end

          # {name => [macro, options]} of the model itself.
          def associations(model) = @associations.fetch(model.name, {})

          # [[attributes, options], ...] of the model itself, in order.
          def validations(model) = @validations.fetch(model.name, [])
        end

        # Ruby calls it for `class Model` before the class's body runs.
        module Watch
          def const_added(name)
            super
            const_get(name).singleton_class.prepend(Macros) if name == :Model && Declarations.watching?
          end
        end

        module Macros
          MACROS.each do |macro|
            define_method(macro) do |name, **options|
              Declarations.add_association(self, macro, name, options)
              super(name, **options)
            end
          end

          def validates(*args)
            Declarations.add_validation(self, args)
            super
          end
        end
      end
    end
  end
end
