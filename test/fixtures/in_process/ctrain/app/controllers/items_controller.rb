class ItemsController < ApplicationController
  allow_unauthenticated_access

  def index
    render plain: "items at #{request.path}"
  end
end
