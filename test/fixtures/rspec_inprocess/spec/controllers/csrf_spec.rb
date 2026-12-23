require "rails_helper"

# With config.csrf on (CSRF=1).
RSpec.describe NoticesController, type: :controller do
  it "refuses a request without the token, as the server does" do
    post :create, params: { notice: { text: "x" } }
    expect(response).to have_http_status(:forbidden)
    expect(assigns).to be_empty
  end
end
