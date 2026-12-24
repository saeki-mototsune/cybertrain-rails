Rails.application.routes.draw do
  get "/rails", to: "reports#index"
  get "/admin/reports", to: "admin/reports#index"
  cybertrain "/articles"
  cybertrain "/exchange"
  cybertrain "/plain", etag: true
  cybertrain "/api/v2", strip_prefix: true
  get "/articles", to: "reports#index"
  # Rails still has this action of a controller that moved.
  get "/old/articles", to: "articles#index"
end
