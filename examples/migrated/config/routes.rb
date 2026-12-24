Rails.application.routes.draw do
  cybertrain "/articles"
  cybertrain { get "/", as: nil }

  resources :articles do
    resources :comments, only: %i[ create destroy ]
  end

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  get "up" => "rails/health#show", as: :rails_health_check

  root "articles#index"
end
