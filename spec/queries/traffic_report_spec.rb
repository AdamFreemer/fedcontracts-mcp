require "rails_helper"

RSpec.describe TrafficReport do
  let(:now) { Time.zone.parse("2026-12-08 12:00") }
  let(:report) { described_class.new(window: "7d", now:) }

  around { |ex| travel_to(now) { ex.run } }

  before do
    create(:request_log, rpc_method: "initialize", client_name: "claude-ai", client_version: "0.1.0", ip: "10.0.0.1")
    create(:request_log, :tool_call, client_name: "claude-ai", ip: "10.0.0.1", duration_ms: 20,
                                     tool_arguments: { "agency" => "DHS", "keyword" => "Cloud" })
    create(:request_log, :tool_call, client_name: "claude-ai", ip: "10.0.0.1", duration_ms: 40,
                                     tool_arguments: { "agency" => "dhs" }, occurred_at: 2.days.ago)
    create(:request_log, :tool_call, tool_name: "company_profile", is_error: true, ip: "10.0.0.2", duration_ms: 100,
                                     tool_arguments: { "name" => "Leidos" })
    create(:request_log, rpc_method: "tools/list", ip: "10.0.0.3", user_agent: "openai-mcp")
    create(:request_log, :page, ip: "10.0.0.9", referer: "https://example.org/")
    create(:request_log, kind: "not_found", http_method: "GET", path: "/sse", status: 404)
    create(:request_log, kind: "other", status: 429)
    create(:request_log, :tool_call, occurred_at: 8.days.ago) # outside the window
  end

  it "summarizes the window" do
    expect(report.summary).to include(mcp_requests: 5, tool_calls: 3, tool_errors: 1, initializes: 1,
                                      mcp_unique_ips: 3, tool_unique_ips: 2, page_views: 1, page_unique_ips: 1,
                                      not_found: 1, throttled: 1, p50_ms: 40)
    expect(report.summary[:p95_ms]).to be_between(90, 100)
  end

  it "falls back to the default window for unknown values" do
    expect(described_class.new(window: "1y", now:).window).to eq("7d")
  end

  it "zero-fills daily counts across the window" do
    rows = report.series
    expect(report.bucket).to eq("day")
    expect(rows.size).to eq(8)
    expect(rows.last).to include(at: now.utc.beginning_of_day, tool_calls: 2, other_mcp: 2, page_views: 1, tool_unique_ips: 2)
    expect(rows.find { |r| r[:at] == 2.days.ago.utc.beginning_of_day }).to include(tool_calls: 1)
    expect(rows.first).to include(tool_calls: 0, page_views: 0)
  end

  it "buckets the 24h window by hour" do
    rows = described_class.new(window: "24h", now:).series
    expect(rows.size).to eq(25)
    expect(rows.last[:at]).to eq(now.utc.beginning_of_hour)
    expect(rows.find { |r| r[:at] == 1.hour.ago.utc.beginning_of_hour }).to include(tool_calls: 2, page_views: 1)
  end

  describe "audience" do
    before do
      create(:request_log, :tool_call, bot: true, tool_name: "__probe__", client_name: "mcpbeat", ip: "10.0.0.50")
      create(:request_log, rpc_method: "tools/list", bot: true, ip: "10.0.0.50")
    end

    it "shows people by default and counts what it hides" do
      expect(report.audience).to eq("people")
      expect(report.summary).to include(tool_calls: 3, mcp_requests: 5)
      expect(report.bot_requests).to eq(2)
    end

    it "shows only bots" do
      bots = described_class.new(audience: "bots", now:)
      expect(bots.summary).to include(tool_calls: 1, mcp_requests: 2)
      expect(bots.clients.first).to include(name: "mcpbeat")
    end

    it "shows everything, and falls back to people for unknown values" do
      expect(described_class.new(audience: "all", now:).summary).to include(tool_calls: 4, mcp_requests: 7)
      expect(described_class.new(audience: "aliens", now:).audience).to eq("people")
    end
  end

  it "ranks tools with errors and latency" do
    expect(report.tools.first).to include(name: "search_awards", calls: 2, errors: 0, unique_ips: 1, p50_ms: 30)
    expect(report.tools.last).to include(name: "company_profile", errors: 1)
  end

  it "groups clients, unknown included" do
    expect(report.clients.first).to include(name: "claude-ai", tool_calls: 2, requests: 3, latest_version: "0.1.0")
    expect(report.clients.map { |c| c[:name] }).to include("(unknown)")
  end

  it "counts tool argument values case-insensitively" do
    expect(report.top_arguments("agency")).to eq([ { value: "dhs", count: 2 } ])
    expect(report.top_arguments("name")).to eq([ { value: "leidos", count: 1 } ])
    expect(report.top_arguments("state")).to eq([])
  end

  it "lists recent tool calls newest first" do
    expect(report.recent_tool_calls.map(&:tool_name)).to eq(%w[company_profile search_awards search_awards])
  end

  it "ranks user agents, RPC methods, IPs, referrers and 404 paths" do
    expect(report.user_agents.map { |r| r[:value] }).to include("openai-mcp", "test-agent")
    expect(report.rpc_methods.first).to eq(value: "tools/call", count: 3)
    expect(report.top_ips.first).to include(ip: "10.0.0.1", requests: 3, tool_calls: 2, client: "claude-ai")
    expect(report.referrers).to eq([ { value: "https://example.org/", count: 1 } ])
    expect(report.not_found_paths).to eq([ { value: "/sse", count: 1 } ])
  end
end
