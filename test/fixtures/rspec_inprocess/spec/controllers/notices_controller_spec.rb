require "rails_helper"

RSpec.describe NoticesController, type: :controller do
  render_views

  it "is tagged by itself and keeps its type" do |example|
    expect(example.metadata).to include(cybertrain: true, type: :controller)
    expect(controller).to be_a(NoticesController)
  end

  it "renders a page" do
    get :index, params: { title: "Hello" }
    expect(response).to have_http_status(:ok)
    expect(response).to be_successful
    expect(response).to render_template(:index)
    expect(response).to render_template("notices/index")
    expect(response).to render_template(layout: "application")
    expect(response).not_to render_template(:show)
    expect(assigns(:title)).to eq "Hello"
    expect(assigns[:title]).to eq "Hello"
    expect(assigns(:none)).to be_nil
    expect(response.body).to include("<h1>Hello</h1>")
    expect(response.media_type).to eq "text/html"
    expect(request.path).to eq "/notices"
  end

  it "keeps the session from one request to the next" do
    get :index, session: { visits: 4 }
    expect(assigns(:visits)).to eq "5"
    get :index
    expect(session[:visits]).to eq "6"
  end

  it "starts without a session" do
    get :index
    expect(session[:visits]).to eq "1"
  end

  it "takes and gives JSON" do
    get :show, params: { id: 3 }, format: :json
    expect(response.parsed_body).to eq("id" => "3")
    get :show, params: { id: 3, format: :json }
    expect(response.parsed_body).to eq("id" => "3")
    post :create, params: { notice: { text: "as JSON" } }, as: :json
    expect(response.parsed_body).to include("text" => "as JSON")
    expect(response.parsed_body["seen"]["content-type"]).to eq "application/json"
  end

  it "takes a body" do
    post :create, body: { notice: { text: "raw" } }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
    expect(response.parsed_body).to include("text" => "raw")
  end

  it "sends headers, xhr, cookies, and reads cookies and flash" do
    cookies[:theme] = "dark"
    cookies.signed[:reader] = "9"
    request.headers["X-Token"] = "secret"
    post :create, params: { notice: { text: "form" } }, xhr: true
    expect(response.parsed_body).to include("remembered" => "dark", "owner" => "9")
    expect(response.parsed_body["seen"]).to include("x-token" => "secret", "x-requested-with" => "XMLHttpRequest")
    expect(cookies[:last]).to eq "form"
    expect(response.cookies["last"]).to eq "form"
    expect(cookies.signed[:owner]).to eq "7"
    expect(flash[:notice]).to eq "made"
    expect(flash.now[:alert]).to eq "now"
    post :create, headers: { "X-Token" => "other" }
    expect(assigns(:seen)["x-token"]).to eq "other"
  end

  it "uploads a file" do
    patch :update, params: { id: 1, file: fixture_file_upload("note.txt", "text/plain") }
    expect(response.body).to eq "note.txt 6"
    put :update, params: { id: 1, file: fixture_file_upload("note.txt", "text/plain") }
    expect(response).to have_http_status(200)
  end

  it "runs the before_actions" do
    delete :destroy, params: { id: 1 }
    expect(response).to redirect_to("/session/new")
    expect(response).to redirect_to(new_session_path)
    expect(session[:gone]).to be_nil
  end

  it "signs in through the session" do
    user = create(:user)
    signed = Session.create!(user_id: user.id, last_active_at: Time.current)
    delete :destroy, params: { id: 1 },
                     session: { session_id: signed.id, password_key: Cybertrain::Password.session_key(user.password_digest) }
    expect(response).to redirect_to(notices_path)
    expect(response).to redirect_to(notices_url)
    expect(notices_url).to eq "http://test.host/notices"
    expect(response).to redirect_to(action: :index)
    expect(response).not_to redirect_to("/elsewhere")
    expect(session[:gone]).to eq "1"
  end

  it "can stub the controller" do
    allow(controller).to receive(:require_authentication)
    delete :destroy, params: { id: 1 }
    expect(response).to redirect_to(notices_path)
    expect(controller).to have_received(:require_authentication)
  end

  it "answers rescue_from, or raises" do
    get :closed_page
    expect(response).to have_http_status(:service_unavailable)
    bypass_rescue
    expect { get :closed_page }.to raise_error(NoticesController::Closed)
  end

  it "raises for a missing parameter, as Rails' controller specs do" do
    expect { post :demand }.to raise_error(ActionController::ParameterMissing, /notice/)
    post :demand, params: { notice: { text: "x" } }
    expect(response).to have_http_status(:no_content)
  end

  it "answers HEAD" do
    head :show, params: { id: 1 }
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq ""
  end

  it "names what has no route" do
    expect { get :nothing }.to raise_error(ActionController::UrlGenerationError, /leads GET to NoticesController#nothing/)
    expect { get :show }.to raise_error(ActionController::UrlGenerationError, %r{it has GET /notices/:id})
    expect { get :taken }.to raise_error(Cybertrain::Rails::Error, /reached ExchangeController#echo, not NoticesController#taken/)
  end

  it "refuses an action that is not the one it asked for" do
    expect { get :show, params: { id: "fresh" } }
      .to raise_error(Cybertrain::Rails::Error, /reached NoticesController#fresh, not NoticesController#show/)
    get :fresh
    expect(response).to have_http_status(:ok)
  end

  it "refuses a path without its parameter" do
    [nil, ""].each do |id|
      expect { get :show, params: { id: id } }.to raise_error(ActionController::UrlGenerationError, %r{it has GET /notices/:id})
    end
    get :index, params: { title: nil }
    expect(response).to have_http_status(:ok)
  end

  it "refuses a 404 the action did not give" do
    get :absent
    expect(response).to have_http_status(:not_found)
    allow(Cybertrain::Rails::InProcess).to receive(:call).and_return([404, {}, ["Not Found"]])
    expect { get :absent }.to raise_error(Cybertrain::Rails::Error, /reached no action, not NoticesController#absent/)
  end

  it "does not count what a mail renders" do
    get :mailed
    expect(response).to render_template(nil)
    expect(response).not_to render_template(:sold)
  end

  it "moves the clock of the controller" do
    travel_to(Time.utc(2001, 2, 3)) { get :index }
    expect(response["date"].to_s).to satisfy { |date| date.empty? || date.include?("2001") }
  end

  it "refuses what it cannot do" do
    unsupported = Cybertrain::Rails::RSpec::NotSupported
    expect { self.class.controller { nil } }.to raise_error(unsupported, /anonymous controller .*not supported.*in this process/)
    expect { self.class.routes { nil } }.to raise_error(unsupported, /routes \{ \.\.\. \} is not supported/)
  end
end
