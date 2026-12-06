class HelloController < ActionController::Base
  def index
    render plain: "hello from rails"
  end
end
