Rails.application.routes.draw do
  get "/rails", to: "reports#index"
  get "/rails/setup", to: "reports#index", as: :setup
  get "/old/articles", to: "articles#index"
  cybertrain "/articles"
  cybertrain "/exchange"
  cybertrain "/notices"
  cybertrain "/passwords"
  cybertrain "/session"
end
