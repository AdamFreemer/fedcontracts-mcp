require "rails_helper"

RSpec.describe RequestLog do
  describe ".client_for" do
    it "returns the latest initialize client for the same IP and user agent within a day" do
      create(:request_log, rpc_method: "initialize", client_name: "old", client_version: "1", occurred_at: 3.hours.ago)
      create(:request_log, rpc_method: "initialize", client_name: "claude-ai", client_version: "2", occurred_at: 1.hour.ago)

      expect(described_class.client_for(ip: "203.0.113.5", user_agent: "test-agent")).to eq([ "claude-ai", "2" ])
    end

    it "ignores other agents and stale handshakes" do
      create(:request_log, rpc_method: "initialize", client_name: "x", user_agent: "other")
      create(:request_log, rpc_method: "initialize", client_name: "y", occurred_at: 2.days.ago)

      expect(described_class.client_for(ip: "203.0.113.5", user_agent: "test-agent")).to eq([ nil, nil ])
    end
  end

  describe ".prune" do
    it "deletes logs older than the retention window" do
      old = create(:request_log, occurred_at: (RequestLog::RETENTION + 1.day).ago)
      recent = create(:request_log, occurred_at: 1.day.ago)

      expect(described_class.prune).to eq(1)
      expect(described_class.pluck(:id)).to eq([ recent.id ])
      expect(described_class.exists?(old.id)).to be(false)
    end
  end

  describe ".bot?" do
    it "flags self-identified crawlers, monitors and probe tools" do
      expect(described_class.bot?(user_agent: "mcpbeat/0.1 (+https://mcpbeat.com/bot/; liveness check)")).to be(true)
      expect(described_class.bot?(user_agent: "HostedMCPBot/1.0")).to be(true)
      expect(described_class.bot?(client_name: "glama")).to be(true)
      expect(described_class.bot?(client_name: "AgentWebCensus")).to be(true)
      expect(described_class.bot?(tool_name: "__verifymcp_auth_probe_38ceb73b09e57e06__")).to be(true)
    end

    it "does not flag real clients or generic HTTP libraries" do
      expect(described_class.bot?(user_agent: "Claude-User", client_name: "claude-ai", tool_name: "search_awards")).to be(false)
      expect(described_class.bot?(user_agent: "node", client_name: "mcp-remote")).to be(false)
      expect(described_class.bot?(user_agent: "python-httpx/0.28.1")).to be(false)
      expect(described_class.bot?(client_name: "Cursor")).to be(false)
      expect(described_class.bot?).to be(false)
    end
  end

  it "validates kind" do
    expect(build(:request_log, kind: "bogus")).not_to be_valid
  end
end
