Rails.application.routes.draw do
  get "/hello", to: "hello#index"
  cybertrain "/ctrain"
  # A path both applications answer: cybertrain first, Rails' controller
  # when config.cybertrain.on_unreachable passes.
  cybertrain do
    get "/both"
  end
  get "/both", to: "hello#index"
end
