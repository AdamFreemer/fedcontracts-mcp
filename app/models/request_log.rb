# One HTTP request, written by RequestLogger. Read by TrafficReport for /admin.
class RequestLog < ApplicationRecord
  RETENTION = 180.days

  KINDS = %w[mcp page not_found other].freeze

  # Crawlers, MCP directories, liveness monitors and research scanners name
  # themselves in the user agent or the initialize clientInfo. Generic HTTP
  # libraries (node, python-httpx) are NOT bots here: mcp-remote, which Claude
  # Desktop users run, sends "node". Probe tools are named like __verify_probe__.
  BOT_PATTERN = Regexp.new(
    "bot|crawl|spider|probe|liveness|census|index|watch|health|monitor|scan|research|uptime|" \
    "glama|mcpbeat|verifymcp|reliability|sealkeeper|legion|factanker|doctor",
    Regexp::IGNORECASE
  )
  PROBE_TOOL = /\A__.*__\z/

  def self.bot?(user_agent: nil, client_name: nil, tool_name: nil)
    [ user_agent, client_name ].any? { |v| v.to_s.match?(BOT_PATTERN) } || tool_name.to_s.match?(PROBE_TOOL)
  end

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
