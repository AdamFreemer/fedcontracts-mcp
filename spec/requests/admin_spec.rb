require "rails_helper"

RSpec.describe "GET /admin", type: :request do
  def auth(user = "adam", password = "s3cret")
    { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials(user, password) }
  end

  context "without credentials configured" do
    it "does not exist" do
      get "/admin"
      expect(response).to have_http_status(:not_found)
    end
  end

  context "with credentials configured" do
    around do |ex|
      original = ENV.values_at("ADMIN_USER", "ADMIN_PASSWORD")
      ENV["ADMIN_USER"], ENV["ADMIN_PASSWORD"] = "adam", "s3cret"
      ex.run
    ensure
      ENV["ADMIN_USER"], ENV["ADMIN_PASSWORD"] = original
    end

    it "asks for a password" do
      get "/admin"
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("Basic")
    end

    it "rejects a wrong password" do
      get "/admin", headers: auth("adam", "nope")
      expect(response).to have_http_status(:unauthorized)
    end

    it "renders the dashboard with logged traffic" do
      create(:request_log, :tool_call, tool_name: "company_profile", tool_arguments: { "name" => "Leidos" },
                                       client_name: "claude-ai", result_summary: "Leidos: 120 awards")
      create(:request_log, :page, referer: "https://example.org/")

      get "/admin", headers: auth, params: { window: "30d" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("company_profile", "Leidos: 120 awards", "claude-ai", "https://example.org/", "leidos")
    end

    it "hides bots by default and shows them on request" do
      create(:request_log, :tool_call, tool_name: "__probe_tool__", bot: true, client_name: "mcpbeat")

      get "/admin", headers: auth
      expect(response.body).not_to include("__probe_tool__")
      expect(response.body).to include("1 bot requests hidden")

      get "/admin", headers: auth, params: { audience: "bots", window: "24h" }
      expect(response.body).to include("__probe_tool__", "mcpbeat", "per hour")
    end

    it "is not indexed" do
      get "/admin", headers: auth
      expect(response.body).to include('name="robots" content="noindex, nofollow"')
    end
  end
end
