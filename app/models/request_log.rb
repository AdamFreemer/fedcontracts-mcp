# One HTTP request, written by RequestLogger. Read by TrafficReport for /admin.
class RequestLog < ApplicationRecord
  RETENTION = 180.days

  KINDS = %w[mcp page not_found other].freeze

  validates :kind, inclusion: { in: KINDS }

  # The client name an MCP client sent in its latest `initialize` from the same IP
  # and user agent. Stateless transport: later calls don't carry it themselves.
  def self.client_for(ip:, user_agent:, since: 1.day.ago)
    return [ nil, nil ] if ip.blank?

    where(rpc_method: "initialize", ip:, user_agent:)
      .where(occurred_at: since..)
      .where.not(client_name: nil)
      .order(id: :desc)
      .pick(:client_name, :client_version) || [ nil, nil ]
  end

  def self.prune(before: RETENTION.ago)
    where(occurred_at: ...before).delete_all
  end
end
