require "rails_helper"

RSpec.describe "MCP endpoint", type: :request do
  describe "initialize" do
    it "completes the handshake and identifies the server" do
      body = mcp_request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "rspec", version: "0" } })

      expect(response).to have_http_status(:ok)
      expect(body.dig("result", "serverInfo")).to include("name" => "fedcontracts", "version" => Fedcontracts::VERSION)
      expect(body.dig("result", "capabilities")).to have_key("tools")
      expect(body.dig("result", "instructions")).to include("USAspending")
      expect(response.headers["Mcp-Session-Id"]).to be_nil
    end
  end

  describe "tools/list" do
    it "lists the tools with valid, closed input schemas" do
      tools = mcp_request("tools/list").dig("result", "tools")

      expect(tools.map { |t| t["name"] }).to eq(%w[search_awards recent_awards expiring_contracts company_profile open_opportunities])
      tools.each do |tool|
        expect(tool["description"]).to be_present
        expect(tool["inputSchema"]).to include("type" => "object", "additionalProperties" => false)
        expect(JSONSchemer.valid_schema?(tool["inputSchema"])).to be(true)
        expect(tool.dig("annotations", "readOnlyHint")).to be(true)
      end
    end
  end

  describe "tools/call search_awards" do
    let!(:data) { build_query_fixtures }

    before { create(:sync_run, :succeeded, finished_at: Time.zone.parse("2026-11-27 06:00")) }

    around { |ex| travel_to(QueryFixtures::TODAY.in_time_zone.change(hour: 12)) { ex.run } }

    it "returns matching awards as structured content and text" do
      result = call_tool("search_awards", { keyword: "DID(IT)", agency: "USCIS" })

      expect(result["isError"]).to be(false)
      expect(result.dig("content", 0, "text")).to start_with("1 awards matched; showing 1")
      expect(JSON.parse(result.dig("content", 1, "text"))).to eq(result["structuredContent"])
      expect(result.dig("structuredContent", "awards", 0)).to have_key("current_period_ended") # on every tool, not only expiring

      sc = result["structuredContent"]
      expect(sc).to include("total_count" => 1, "matched_agencies" => [ "U.S. Citizenship and Immigration Services" ])
      expect(sc["data_freshness"]).to include("last_successful_sync" => "2026-11-27T06:00:00Z", "stale" => false)
      expect(sc["awards"].first).to include(
        "piid" => "70SBUR22F00000004",
        "recipient" => { "name" => "EXCELLA, LLC", "uei" => "KMKUAFKECJ83" },
        "agency_abbreviation" => "DHS",
        "amount" => 65_538_173.03,
        "signed_date" => "2026-11-07",
        "url" => a_string_starting_with("https://www.usaspending.gov/award/")
      )
    end

    it "applies limit and reports the full count" do
      sc = call_tool("search_awards", { limit: 1 })["structuredContent"]
      expect(sc).to include("total_count" => 4, "returned" => 1)
    end

    it "pages with offset and reports next_offset until the last page" do
      first = call_tool("search_awards", { limit: 3 })["structuredContent"]
      expect(first).to include("offset" => 0, "next_offset" => 3)
      last = call_tool("search_awards", { limit: 3, offset: 3 })["structuredContent"]
      expect(last).to include("returned" => 1, "offset" => 3, "next_offset" => nil)
      expect(last["awards"].first["piid"]).not_to eq(first["awards"].first["piid"])
    end

    it "returns an empty result, not an error, when nothing matches" do
      result = call_tool("search_awards", { keyword: "no such thing" })
      expect(result["isError"]).to be(false)
      expect(result.dig("structuredContent", "awards")).to eq([])
    end

    it "reports an unmatched agency as a tool error with guidance" do
      result = call_tool("search_awards", { agency: "Department of Nothing" })
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("No agency matched")
    end

    it "rejects out-of-range, wrongly typed, and unknown arguments as tool errors" do
      [ { limit: 500 }, { limit: 51 }, { days: 0 }, { days: "ninety" }, { state: "Virginia" }, { bogus: 1 },
        { keyword: "x" * 201 } ].each do |args|
        result = call_tool("search_awards", args)
        expect(result["isError"]).to be(true), "expected #{args} to be rejected"
        expect(result.dig("content", 0, "text")).to start_with("Invalid arguments")
      end
    end

    it "filters by set-aside, offers, and vehicle and returns the capture fields" do
      sc = call_tool("search_awards", { set_aside: "small_business", max_offers: 3, vehicle: "47QTCA" })["structuredContent"]

      expect(sc["total_count"]).to eq(1)
      expect(sc["awards"].first).to include(
        "piid" => "70SBUR22F00000004", "set_aside_code" => "SBA", "set_aside" => "SMALL BUSINESS SET ASIDE - TOTAL",
        "offers_received" => 3, "parent_idv_piid" => "47QTCA22D0057", "incumbent_small_business" => true,
        "solicitation_number" => nil, "pricing_type" => nil
      )
    end

    it "rejects bad capture-filter input" do
      [ { max_offers: 0 }, { max_offers: "two" }, { set_aside: "small business" }, { vehicle: "47%" }, { vehicle: "x" } ].each do |args|
        expect(call_tool("search_awards", args)["isError"]).to be(true), "expected #{args} to be rejected"
      end
    end

    it "hides internal errors from the client" do
      allow(AwardSearch).to receive(:new).and_raise(ActiveRecord::StatementInvalid, "PG::Error: SELECT secret FROM awards")
      allow(Rails.error).to receive(:report)

      body = mcp_request("tools/call", { name: "search_awards", arguments: {} })

      expect(body.to_json).not_to include("SELECT", "PG::", "secret")
      expect(Rails.error).to have_received(:report)
    end
  end

  describe "tools/call for the other tools" do
    let!(:data) { build_query_fixtures }

    around { |ex| travel_to(QueryFixtures::TODAY.in_time_zone.change(hour: 12)) { ex.run } }

    describe "recent_awards" do
      it "returns recent awards and a company summary" do
        result = call_tool("recent_awards", { agency: "VA" })

        expect(result["isError"]).to be(false)
        sc = result["structuredContent"]
        expect(sc["total_count"]).to eq(2)
        expect(sc["recipients"].map { |r| r["name"] }).to eq([ "ODDBALL, INC.", "AGILE SIX APPLICATIONS, INC" ])
        expect(sc["recipients"].first).to include("award_count" => 1, "total_amount" => 71_525_998.0)
        expect(sc["awards"].map { |a| a["piid"] }.first).to eq("36C10B22F0126")
        expect(sc).to have_key("data_freshness")
        expect(result.dig("content", 0, "text")).to include("top: ODDBALL, INC. $71,525,998")
      end

      it "rejects a window beyond 365 days and an unmatched agency" do
        expect(call_tool("recent_awards", { days: 400 })["isError"]).to be(true)
        expect(call_tool("recent_awards", { agency: "Nowhere Agency" }).dig("content", 0, "text")).to include("No agency matched")
      end
    end

    describe "expiring_contracts" do
      it "labels each contract's option status" do
        sc = call_tool("expiring_contracts", { agency: "VA" })["structuredContent"]

        by_piid = sc["contracts"].index_by { |c| c["piid"] }
        expect(by_piid["36C10D21N0007"]).to include("option_status" => "final_period", "final_end_date" => "2027-03-07",
                                                   "recipient" => include("name" => "ACCENTURE FEDERAL SERVICES LLC"))
        expect(by_piid["36C10B22F0126"]).to include("option_status" => "options_remaining", "potential_end_date" => "2029-05-15",
                                                   "current_period_ended" => false)
        expect(by_piid["36C10D21N0007"]["current_period_ended"]).to be(true) # current period lapsed; options run to 2027
      end

      it "filters to recompetes and summarizes status counts" do
        result = call_tool("expiring_contracts", { recompete_only: true })

        expect(result.dig("structuredContent", "contracts").map { |c| c["piid"] }).to eq(%w[70SBUR22F00000004 36C10D21N0007])
        expect(result.dig("content", 0, "text")).to include("2 final_period, 0 options_remaining, 0 unknown")
        expect(result.dig("content", 0, "text")).to include("2 contracts in the window have unknown option status")
        expect(result.dig("structuredContent", "unchecked_count")).to eq(2)
      end

      it "filters by capture fields" do
        sc = call_tool("expiring_contracts", { max_offers: 1 })["structuredContent"]
        expect(sc["contracts"].map { |c| c["piid"] }).to eq(%w[36C10B22F0126])
        expect(sc["contracts"].first).to include("set_aside_code" => "NONE", "offers_received" => 1, "incumbent_small_business" => false)
        expect(call_tool("expiring_contracts", { set_aside: "8A" }).dig("structuredContent", "total_count")).to eq(1)
      end

      it "starts the window later, pages with offset, and reports the window" do
        sc = call_tool("expiring_contracts", { starting_in_days: 50, within_days: 100, limit: 1 })["structuredContent"]
        expect(sc).to include("total_count" => 2, "returned" => 1, "offset" => 0, "next_offset" => 1,
                              "window_start" => "2027-01-16", "window_end" => "2027-04-26")
        last = call_tool("expiring_contracts", { starting_in_days: 50, within_days: 100, limit: 1, offset: 1 })["structuredContent"]
        expect(last).to include("returned" => 1, "next_offset" => nil)
        expect(last["contracts"].first["piid"]).not_to eq(sc["contracts"].first["piid"])
      end

      it "rejects bad input" do
        expect(call_tool("expiring_contracts", { within_days: 0 })["isError"]).to be(true)
        expect(call_tool("expiring_contracts", { recompete_only: "yes" })["isError"]).to be(true)
        expect(call_tool("expiring_contracts", { max_offers: 1001 })["isError"]).to be(true)
        expect(call_tool("expiring_contracts", { set_aside: "SBA;--" })["isError"]).to be(true)
        expect(call_tool("expiring_contracts", { starting_in_days: 731 })["isError"]).to be(true)
        expect(call_tool("expiring_contracts", { work_type: "both" })["isError"]).to be(true)
      end
    end

    describe "open_opportunities" do
      it "returns opportunities with likely-incumbent candidates" do
        agency = create(:agency, toptier_code: "911", abbreviation: "ZZZ", name: "Test Department")
        incumbent = create(:award, awarding_agency: agency, naics_code: "518210",
                           description: "Cloud hosting platform operations", amount: 5_000_000,
                           end_date: QueryFixtures::TODAY + 120, recipient: create(:recipient, name: "CLOUDCO LLC"))
        create(:opportunity, notice_id: "req-opp-1", agency_cgac: "911", naics_code: "518210",
               title: "Cloud Hosting Platform Operations Recompete", base_type: "Sources Sought",
               ui_link: "https://sam.gov/opp/req-opp-1/view")

        sc = call_tool("open_opportunities", { agency: "ZZZ", naics_code: "518210" })["structuredContent"]
        expect(sc["total_count"]).to eq(1)
        opp = sc["opportunities"].first
        expect(opp).to include("notice_id" => "req-opp-1", "sam_url" => "https://sam.gov/opp/req-opp-1/view",
                               "status" => "no_deadline", "notice_count" => 1, "candidate_pool_size" => 1, "text_flags" => [])
        expect(opp["incumbent_candidates"].first).to include("incumbent" => include("name" => "CLOUDCO LLC"),
                                                             "confidence" => "close_title_match", "url" => incumbent.usaspending_url)
      end

      it "resolves a sub-agency acronym such as USCIS instead of rejecting it" do
        dhs = Agency.find_by!(abbreviation: "DHS")
        create(:opportunity, notice_id: "req-uscis", agency_cgac: dhs.toptier_code, naics_code: "541511",
               sub_tier: "US CITIZENSHIP AND IMMIGRATION SERVICES", title: "USCIS case management modernization")

        result = call_tool("open_opportunities", { agency: "USCIS" })
        expect(result["isError"]).to be(false)
        expect(result.dig("structuredContent", "opportunities").map { |o| o["notice_id"] }).to eq([ "req-uscis" ])
        expect(result.dig("content", 0, "text")).to include("Sub-agency matched on SAM sub-tier")
      end

      it "reports an unmatched agency and rejects bad input" do
        expect(call_tool("open_opportunities", { agency: "Nowhere Agency" }).dig("content", 0, "text")).to include("No agency matched")
        expect(call_tool("open_opportunities", { naics_code: "abc" })["isError"]).to be(true)
        expect(call_tool("open_opportunities", { notice_type: "nope" })["isError"]).to be(true)
        expect(call_tool("open_opportunities", { due_within_days: 0 })["isError"]).to be(true)
      end
    end

    describe "company_profile" do
      it "returns a profile for a unique name" do
        result = call_tool("company_profile", { name: "Excella" })

        sc = result["structuredContent"]
        expect(sc["status"]).to eq("found")
        expect(sc["profile"]).to include("name" => "EXCELLA, LLC", "award_count" => 2, "ueis" => [ "KMKUAFKECJ83" ])
        expect(sc.dig("profile", "top_agencies", 0)).to include("abbreviation" => "DHS")
        expect(sc.dig("profile", "quarterly_trend").size).to eq(8)
        expect(sc.dig("profile", "top_vehicles", 0)).to include("parent_idv_piid" => "47QTCA22D0057", "award_count" => 1)
        expect(sc.dig("profile", "set_aside_share")).to eq("small_business_count" => 1, "reported_count" => 1, "share" => 1.0)
        expect(sc.dig("profile", "recent_awards", 0, "piid")).to eq("70SBUR22F00000004")
        expect(result.dig("content", 0, "text")).to start_with("EXCELLA, LLC: 2 awards")
      end

      it "finds by UEI" do
        sc = call_tool("company_profile", { uei: "C47BNA8GM833" })["structuredContent"]
        expect(sc.dig("profile", "name")).to eq("ACCENTURE FEDERAL SERVICES LLC")
      end

      it "returns candidates when ambiguous" do
        create(:recipient, name: "ODDBALL ANALYTICS LLC", recipient_key: "oddball-analytics")
        result = call_tool("company_profile", { name: "oddball" })

        expect(result["isError"]).to be(false)
        expect(result.dig("structuredContent", "status")).to eq("ambiguous")
        expect(result.dig("structuredContent", "candidates").map { |c| c["name"] }).to include("ODDBALL, INC.", "ODDBALL ANALYTICS LLC")
        expect(result.dig("content", 0, "text")).to include("ask the user which one")
      end

      it "reports not found as a normal result" do
        sc = call_tool("company_profile", { name: "zzzqqq" })["structuredContent"]
        expect(sc["status"]).to eq("not_found")
      end

      it "requires a name or UEI and validates the UEI format" do
        expect(call_tool("company_profile", {}).dig("content", 0, "text")).to eq("Provide name or uei.")
        expect(call_tool("company_profile", { name: "  " })["isError"]).to be(true)
        expect(call_tool("company_profile", { uei: "short" })["isError"]).to be(true)
      end
    end
  end

  describe "request size" do
    it "rejects oversized bodies" do
      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list", params: { pad: "x" * 70_000 } }.to_json,
                   headers: McpHelpers::MCP_HEADERS
      expect(response).to have_http_status(:payload_too_large)
    end
  end

  describe "protocol errors" do
    it "returns a JSON-RPC error for an unknown tool" do
      body = mcp_request("tools/call", { name: "nope", arguments: {} })
      expect(body.dig("error", "code")).to eq(-32602)
    end

    it "returns a parse error for invalid JSON" do
      post "/mcp", params: "not json", headers: McpHelpers::MCP_HEADERS
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body).dig("error", "code")).to eq(-32700)
    end

    it "does not serve GET (no SSE stream in stateless mode)" do
      get "/mcp", headers: McpHelpers::MCP_HEADERS
      expect(response).to have_http_status(:method_not_allowed)
    end

    it "rejects requests for hosts that are not allowed" do
      host! "evil.example.com"
      mcp_request("tools/list")
      expect(response).to have_http_status(:forbidden)
    end

    it "accepts hosts listed in MCP_ALLOWED_HOSTS" do
      host! "fedcontracts.example.com"
      original = ENV["MCP_ALLOWED_HOSTS"]
      ENV["MCP_ALLOWED_HOSTS"] = "fedcontracts.example.com"
      expect(mcp_request("tools/list").dig("result", "tools")).to be_present
    ensure
      ENV["MCP_ALLOWED_HOSTS"] = original
    end
  end
end
