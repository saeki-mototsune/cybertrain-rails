module Cybertrain
  module Rails
    # assert_redirected_to (RSpec's redirect_to) after a request cybertrain
    # answered. Action Pack asks the controller for the URL of a record, an
    # Array, a Hash or a route's name; no Rails controller ran here, so the
    # integration session's own url_for makes it. A record of the cybertrain
    # application (config.spec_mode :inprocess) has the path helper named
    # after its model.
    module Redirects
      def assert_redirected_to(target = {}, ...)
        super(redirect_url_of(target), ...)
      end

      private

      def redirect_url_of(target)
        case target
        when String, Regexp, Proc then return target
        end
        return target if !respond_to?(:integration_session) || integration_session.controller
        return integration_session.url_for(target) unless InProcess.loaded? && target.is_a?(Cybertrain::Model)

        public_send("#{target.model_name.underscore.tr("/", "_")}_path", target)
      end
    end
  end
end
