require "rails_helper"

# What a view of the cybertrain application has, and nothing of Action View's.
RSpec.describe ProductsHelper, type: :helper do
  let(:product) { Product.new(name: "Pen", status: "new") }

  it "answers as in a view" do
    expect(helper.product_name(product)).to eq '<b title="/notices/pen">Pen</b>'
    expect(helper.site_name).to eq "cybertrain"
    expect(helper).to be helper
  end

  it "answers without helper. too" do
    expect(product_name(product)).to eq helper.product_name(product)
  end

  it "has no helper of Action View's" do
    expect { helper.product_status(product) }.to raise_error(NameError, /tag/)
    expect { product_status(product) }.to raise_error(NameError, /tag/)
  end

  context "in a group inside" do
    it "is the same" do
      expect { helper.product_status(product) }.to raise_error(NameError, /tag/)
      allow(helper).to receive(:site_name).and_return("stubbed")
      expect(helper.site_name).to eq "stubbed"
    end
  end
end
