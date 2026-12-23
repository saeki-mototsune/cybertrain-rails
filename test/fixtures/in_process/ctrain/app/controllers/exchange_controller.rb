# One action for each thing the exchange between the proxy and the
# application must carry.
class ExchangeController < ApplicationController
  allow_unauthenticated_access

  def echo
    names = %w[host x-user-id x-custom x-forwarded-for x-forwarded-proto content-type content-length cookie accept]
    lines = names.map { |name| "#{name}=#{request.header(name)}" }
    lines << "method=#{request.method}"
    lines << "path=#{request.path}"
    lines << "query=#{request.query_string}"
    lines << "body=#{request.body.bytesize}"
    lines << "text=#{params[:text]}"
    lines << "client_ip=#{request.client_ip}"
    lines << "peer=#{request.remote_addr}"
    lines << "time=#{Time.current.to_i}"
    lines << "probe=#{ENV["PROBE"]}"
    lines << "session=#{request.header("x-cybertrain-rails-session").to_s.empty? ? "none" : "signed"}"
    render plain: lines.join("\n")
  end

  def crumbs
    cookies[:first] = "1"
    cookies[:second] = "2"
    response.set_header("X-Frame-Options", "DENY")
    render plain: "ok"
  end

  def away
    redirect_to "/articles", status: :see_other
  end

  def nothing
    head 204
  end

  def cached
    head 304
  end

  def binary
    send_data(["0001ff80fe00"].pack("H*"), filename: "b.bin")
  end

  def streamed
    stream(content_type: "text/csv") do |out|
      out.write("a,b\n")
      out.write("1,2\n") unless out.closed?
    end
  end

  def events
    stream { |out| out.write("data: 1\n\n") }
  end

  def boom
    raise "boom in the application"
  end

  def missing
    params.require(:article)
    head 200
  end
end
