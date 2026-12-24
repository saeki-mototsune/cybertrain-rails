# What a controller spec sends and reads.
class NoticesController < ApplicationController
  class Closed < StandardError; end

  allow_unauthenticated_access except: [:destroy]
  before_action :count_visit, only: [:index]
  rescue_from Closed, with: :closed

  def index
    @title = params[:title].to_s
    @visits = session[:visits]
    render :index
  end

  def show
    @id = params[:id]
    respond_to do |format|
      format.html { render plain: "notice #{@id}" }
      format.json { render json: { "id" => @id } }
    end
  end

  def create
    names = %w[x-token x-requested-with content-type]
    @seen = names.to_h { |name| [name, request.header(name)] }
    @text = params.nested(:notice)[:text]
    cookies[:last] = @text.to_s
    cookies.signed[:owner] = "7"
    flash[:notice] = "made"
    flash.now[:alert] = "now"
    render json: { "text" => @text, "remembered" => cookies[:theme], "owner" => cookies.signed[:reader], "seen" => @seen }
  end

  def update
    upload = params.upload(:file)
    render plain: "#{upload.original_filename} #{upload.byte_size}"
  end

  def destroy
    session[:gone] = params[:id]
    redirect_to "/notices", status: :see_other
  end

  def closed_page
    raise Closed, "closed"
  end

  def fresh = head(200)

  def demand
    params.require(:notice)
    head 204
  end

  def mailed
    NoticeMailer.sold("a@example.com").deliver_now
    head 204
  end

  def absent = head(404)

  # Another controller's path, under this one's name too (config/routes.rb).
  def taken = head(200)

  private

  def count_visit
    session[:visits] = (session[:visits].to_i + 1).to_s
  end

  def closed
    render plain: "closed", status: :service_unavailable
  end
end
