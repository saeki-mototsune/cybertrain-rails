Rails.application.routes.draw do
  get "/hello", to: "hello#index"
  cybertrain "/ctrain"
  get "/articles/:id", to: "hello#index", as: :article
  # A path both applications answer: cybertrain first, Rails' controller
  # when config.cybertrain.on_unreachable passes.
  cybertrain do
    get "/both"
  end
  get "/both", to: "hello#index"
  # The same body from both, the ETag included (TestHelper.header_mismatches).
  cybertrain do
    get "/fixed", etag: true
  end
  get "/fixed", to: "hello#fixed"
end
