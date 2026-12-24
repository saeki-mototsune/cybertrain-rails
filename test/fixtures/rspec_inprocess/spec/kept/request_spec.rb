require "rails_helper"

# A request goes by the routes, whichever class the group names.
RSpec.describe ApplicationController, type: :request, cybertrain: true do
  it("answers") { expect(get("/notices")).to eq 200 }
end

RSpec.describe ApplicationHelper, type: :helper, cybertrain: false do
  it("is meant") { expect(helper.site_name).to eq "rails" }
end
