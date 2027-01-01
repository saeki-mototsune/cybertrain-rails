class CountJob < ActiveJob::Base
  def perform(product, quantity, note: "")
    product.update(quantity: quantity)
  end
end
