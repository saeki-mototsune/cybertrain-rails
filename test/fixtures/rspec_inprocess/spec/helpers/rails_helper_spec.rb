require "rails_helper"

module OnlyRailsHelper
  def note = tag.span("note")
end

RSpec.describe OnlyRailsHelper, type: :helper do
  it "is Rails' own" do
    expect(helper.note).to eq "<span>note</span>"
    expect(note).to eq "<span>note</span>"
  end
end
