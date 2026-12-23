Cybertrain::Routes.draw do
  resources :articles do |articles|
    articles.resources :comments, only: [:create, :destroy]
  end

  root "articles#index"
end
