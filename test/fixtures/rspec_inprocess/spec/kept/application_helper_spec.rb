require "rails_helper"

# Both applications have one, and the name is Rails'.
RSpec.describe ApplicationHelper, type: :helper do
  it("is Rails'") { expect(helper.site_name).to eq "rails" }
  it("is named once") { expect(helper.site_name).to eq "rails" }
end

RSpec.describe CybertrainApplicationHelper, type: :helper do
  it("is cybertrain's") { expect(helper.site_name).to eq "cybertrain" }
end
