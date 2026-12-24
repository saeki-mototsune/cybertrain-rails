# Both sides have one, and Rails' controllers still need theirs
# (spec_keep_rails).
module Authentication
  extend ActiveSupport::Concern

  included { before_action { @who = "rails" } }
end
