class HelloController < ActionController::Base
  def index
    render plain: "hello from rails"
  end

  def fixed
    render plain: "fixed body"
  end
end
