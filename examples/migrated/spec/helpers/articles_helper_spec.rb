require 'rails_helper'

RSpec.describe ArticlesHelper, type: :helper do
  describe "#status_badge" do
    it "names the status" do
      expect(helper.status_badge(build(:article))).to eq('<span class="badge badge-draft">Draft</span>')
    end
  end
end
