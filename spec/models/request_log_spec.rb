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

  it "validates kind" do
    expect(build(:request_log, kind: "bogus")).not_to be_valid
  end
end
