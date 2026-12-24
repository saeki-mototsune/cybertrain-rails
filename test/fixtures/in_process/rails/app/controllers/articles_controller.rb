class ArticlesController < ApplicationController
  RAILS = true

  def index = render(plain: "rails articles")
end
