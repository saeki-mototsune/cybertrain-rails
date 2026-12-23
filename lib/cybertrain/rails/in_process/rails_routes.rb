module Cybertrain
  module Rails
    module InProcess
      # A Rails route may still lead to a controller that moved: a route the
      # application has kept for some of its actions, or drawn after the
      # cybertrain one to compare the two. Its class is cybertrain's in this
      # process, which Rails cannot dispatch to: the error says so and what
      # to set, in place of a NoMethodError inside Action Pack.
      #
      # Found when a request takes the route, since Rails may draw its routes
      # as late as that. Prepended to ActionDispatch::Request once the
      # application is loaded.
      module RailsRoutes
        def controller_class_for(name)
          found = super
          return found unless found.is_a?(Class) && found <= Cybertrain::Controller

          error = Error.new(InProcess.moved_controller(self, found.to_s))
          InProcess.report(error, env)
          raise error
        end
      end
    end
  end
end
