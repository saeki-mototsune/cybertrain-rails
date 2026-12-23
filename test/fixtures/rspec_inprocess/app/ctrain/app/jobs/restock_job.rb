class RestockJob < Cybertrain::Job::Base
  def perform(args)
    raise "no such product" if args["name"] == "none"

    Product.create!(name: args["name"], status: "draft", quantity: 1)
    nil
  end
end
