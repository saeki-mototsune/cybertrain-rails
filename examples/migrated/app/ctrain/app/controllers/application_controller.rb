class ApplicationController < Cybertrain::Controller
  # Rails answers 404 by itself.
  rescue_from Cybertrain::RecordNotFound, with: :record_not_found

  private

  def record_not_found
    render plain: "Not Found", status: :not_found
  end
end
