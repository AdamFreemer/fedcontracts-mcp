# Aggregates request_logs for the /admin dashboard over a trailing window.
class TrafficReport
  WINDOWS = { "24h" => 1.day, "7d" => 7.days, "30d" => 30.days, "180d" => 180.days }.freeze
  DEFAULT_WINDOW = "7d".freeze
  AUDIENCES = %w[people bots all].freeze
  DEFAULT_AUDIENCE = "people".freeze
  ARGUMENT_KEYS = %w[agency keyword name naics_code state notice_type set_aside].freeze

  attr_reader :window, :since, :audience, :bucket

  # audience: "people" (not identified as a bot), "bots", or "all".
  def initialize(window: DEFAULT_WINDOW, audience: DEFAULT_AUDIENCE, now: Time.current)
    @window = WINDOWS.key?(window) ? window : DEFAULT_WINDOW
    @audience = AUDIENCES.include?(audience) ? audience : DEFAULT_AUDIENCE
    @now = now
    @since = now - WINDOWS.fetch(@window)
    @bucket = @window == "24h" ? "hour" : "day"
  end

  def summary
    calls = tool_calls
    {
      mcp_requests: mcp.count,
      tool_calls: calls.count,
      tool_errors: calls.where(is_error: true).count,
      initializes: mcp.where(rpc_method: "initialize").count,
      mcp_unique_ips: mcp.distinct.count(:ip),
      tool_unique_ips: calls.distinct.count(:ip),
      page_views: logs.where(kind: "page").count,
      page_unique_ips: logs.where(kind: "page").distinct.count(:ip),
      not_found: logs.where(kind: "not_found").count,
      throttled: logs.where(status: 429).count,
      **percentiles(calls)
    }
  end

  # One row per UTC hour (24h window) or day (longer), oldest first, zero-filled.
  def series
    trunc = "date_trunc('#{bucket}', occurred_at)" # occurred_at is stored as UTC
    counts = logs.group(Arel.sql(trunc))
                 .pluck(Arel.sql(trunc),
                        Arel.sql("COUNT(*) FILTER (WHERE rpc_method = 'tools/call')"),
                        Arel.sql("COUNT(*) FILTER (WHERE kind = 'mcp' AND rpc_method IS DISTINCT FROM 'tools/call')"),
                        Arel.sql("COUNT(*) FILTER (WHERE kind = 'page')"),
                        Arel.sql("COUNT(DISTINCT ip) FILTER (WHERE rpc_method = 'tools/call')"))
                 .to_h { |at, *rest| [ at.utc.to_i, rest ] }
    buckets.map do |at|
      tool, other, page, ips = counts.fetch(at.to_i, [ 0, 0, 0, 0 ])
      { at:, tool_calls: tool, other_mcp: other, page_views: page, tool_unique_ips: ips }
    end
  end

  # Bot traffic in the window regardless of audience, so "people" shows what it hides.
  def bot_requests
    RequestLog.where(occurred_at: since.., bot: true).count
  end

  def tools
    tool_calls.group(:tool_name)
              .order(Arel.sql("COUNT(*) DESC"))
              .pluck(:tool_name, Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE is_error)"),
                     Arel.sql("COUNT(DISTINCT ip)"),
                     Arel.sql("percentile_cont(0.5) WITHIN GROUP (ORDER BY duration_ms)"),
                     Arel.sql("percentile_cont(0.95) WITHIN GROUP (ORDER BY duration_ms)"))
              .map { |name, calls, errors, ips, p50, p95| { name:, calls:, errors:, unique_ips: ips, p50_ms: p50&.round, p95_ms: p95&.round } }
  end

  # Client software, from the `initialize` clientInfo (copied onto later calls).
  def clients
    mcp.group(Arel.sql("COALESCE(client_name, '(unknown)')"))
       .order(Arel.sql("COUNT(*) FILTER (WHERE rpc_method = 'tools/call') DESC, COUNT(*) DESC"))
       .limit(25)
       .pluck(Arel.sql("COALESCE(client_name, '(unknown)')"), Arel.sql("COUNT(*)"),
              Arel.sql("COUNT(*) FILTER (WHERE rpc_method = 'tools/call')"), Arel.sql("COUNT(DISTINCT ip)"),
              Arel.sql("MAX(client_version)"))
       .map { |name, requests, calls, ips, version| { name:, requests:, tool_calls: calls, unique_ips: ips, latest_version: version } }
  end

  def user_agents(limit: 25)
    top(mcp, :user_agent, limit:)
  end

  def rpc_methods
    top(mcp, :rpc_method, limit: 25)
  end

  # Most common values of one tool argument (agency, keyword, name...).
  def top_arguments(key, limit: 15)
    expr = "tool_arguments ->> #{RequestLog.connection.quote(key)}"
    tool_calls.where(Arel.sql("#{expr} IS NOT NULL"))
              .group(Arel.sql("lower(#{expr})"))
              .order(Arel.sql("COUNT(*) DESC"))
              .limit(limit)
              .pluck(Arel.sql("lower(#{expr})"), Arel.sql("COUNT(*)"))
              .map { |value, count| { value:, count: } }
  end

  def recent_tool_calls(limit: 50)
    tool_calls.order(id: :desc).limit(limit).to_a
  end

  def top_ips(limit: 25)
    mcp.group(:ip)
       .order(Arel.sql("COUNT(*) DESC"))
       .limit(limit)
       .pluck(:ip, Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE rpc_method = 'tools/call')"),
              Arel.sql("MAX(client_name)"), Arel.sql("MAX(occurred_at)"))
       .map { |ip, requests, calls, client, last_seen| { ip: ip.to_s, requests:, tool_calls: calls, client:, last_seen: } }
  end

  def referrers(limit: 15)
    top(logs.where(kind: "page"), :referer, limit:)
  end

  def not_found_paths(limit: 15)
    top(logs.where(kind: "not_found"), :path, limit:)
  end

  private

  def buckets
    step = bucket == "hour" ? 1.hour : 1.day
    first = bucket == "hour" ? since.utc.beginning_of_hour : since.utc.beginning_of_day
    last = bucket == "hour" ? @now.utc.beginning_of_hour : @now.utc.beginning_of_day
    (0..((last - first) / step).round).map { |i| first + (i * step) }
  end

  def logs
    scope = RequestLog.where(occurred_at: since..)
    case audience
    when "people" then scope.where(bot: false)
    when "bots" then scope.where(bot: true)
    else scope
    end
  end
  def mcp = logs.where(kind: "mcp")
  def tool_calls = logs.where(rpc_method: "tools/call")

  def top(scope, column, limit:)
    scope.where.not(column => nil)
         .group(column)
         .order(Arel.sql("COUNT(*) DESC"))
         .limit(limit)
         .pluck(column, Arel.sql("COUNT(*)"))
         .map { |value, count| { value:, count: } }
  end

  def percentiles(scope)
    p50, p95 = scope.pick(Arel.sql("percentile_cont(0.5) WITHIN GROUP (ORDER BY duration_ms)"),
                          Arel.sql("percentile_cont(0.95) WITHIN GROUP (ORDER BY duration_ms)"))
    { p50_ms: p50&.round, p95_ms: p95&.round }
  end
end
