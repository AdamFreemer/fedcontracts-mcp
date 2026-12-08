require "rails_helper"

RSpec.describe "Request logging", type: :request do
  let(:agent) { McpHelpers::MCP_HEADERS.merge("HTTP_USER_AGENT" => "claude-ai/1.0", "REMOTE_ADDR" => "203.0.113.7") }

  def rpc(method, params = nil, headers: agent)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.compact.to_json, headers:
  end

  it "logs an initialize with the client info" do
    rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "claude-ai", version: "0.1.0" } })

    log = RequestLog.sole
    expect(log).to have_attributes(kind: "mcp", http_method: "POST", path: "/mcp", status: 200,
                                   rpc_method: "initialize", client_name: "claude-ai", client_version: "0.1.0",
                                   protocol_version: "2025-06-18", user_agent: "claude-ai/1.0", is_error: false)
    expect(log.ip.to_s).to eq("203.0.113.7")
  end

  it "logs a tool call with its arguments and summary, and carries the client name forward" do
    rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "claude-ai", version: "0.1.0" } })
    rpc("tools/call", { name: "recent_awards", arguments: { days: 7 } })

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body).dig("result", "content", 0, "text")).to be_present # response still intact

    log = RequestLog.last
    expect(log).to have_attributes(rpc_method: "tools/call", tool_name: "recent_awards",
                                   tool_arguments: { "days" => 7 }, client_name: "claude-ai", is_error: false)
    expect(log.result_summary).to be_present
    expect(log.duration_ms).to be >= 0
  end

  it "does not attribute a client from a different IP" do
    rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "claude-ai", version: "0.1.0" } })
    rpc("tools/list", headers: agent.merge("REMOTE_ADDR" => "198.51.100.9"))

    expect(RequestLog.last.client_name).to be_nil
  end

  it "flags tool errors" do
    rpc("tools/call", { name: "recent_awards", arguments: { agency: "Nonexistent Bureau of Nothing" } })

    log = RequestLog.last
    expect(log.is_error).to be(true)
    expect(log.result_summary).to include("No agency matched")
  end

  it "flags JSON-RPC errors" do
    rpc("tools/call", { name: "no_such_tool", arguments: {} })

    expect(RequestLog.last.is_error).to be(true)
  end

  it "logs unparseable bodies without breaking the response" do
    post "/mcp", params: "{not json", headers: agent

    expect(response.status).to be_between(400, 499)
    expect(RequestLog.last.rpc_method).to eq("(unparseable)")
  end

  it "flags bots by user agent, client name or probe tool name" do
    rpc("tools/list", headers: agent.merge("HTTP_USER_AGENT" => "mcpbeat/0.1 (+https://mcpbeat.com/bot/)"))
    rpc("tools/call", { name: "__verifymcp_probe__", arguments: {} })
    rpc("tools/list")

    expect(RequestLog.order(:id).pluck(:bot)).to eq([ true, true, false ])
  end

  it "logs landing page views with the referrer" do
    get "/", headers: { "HTTP_REFERER" => "https://news.ycombinator.com/" }

    expect(RequestLog.sole).to have_attributes(kind: "page", http_method: "GET", status: 200,
                                               referer: "https://news.ycombinator.com/")
  end

  it "classifies 404s as probes" do
    get "/.well-known/agent.json"

    expect(RequestLog.sole).to have_attributes(kind: "not_found", status: 404, path: "/.well-known/agent.json")
  end

  it "skips uptime pings and the admin page" do
    get "/up"
    get "/health/data"
    get "/admin"

    expect(RequestLog.count).to eq(0)
  end

  it "never breaks the request when logging fails" do
    allow(RequestLog).to receive(:insert).and_raise(ActiveRecord::StatementInvalid, "boom")
    allow(Rails.error).to receive(:report)

    rpc("tools/list")

    expect(response).to have_http_status(:ok)
    expect(Rails.error).to have_received(:report)
  end
end
