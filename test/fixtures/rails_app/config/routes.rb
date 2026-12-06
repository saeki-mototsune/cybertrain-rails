Rails.application.routes.draw do
  get "/hello", to: "hello#index"
  cybertrain "/ctrain"
end
