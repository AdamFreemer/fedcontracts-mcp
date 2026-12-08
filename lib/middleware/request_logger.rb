# Records each request in request_logs for the /admin traffic dashboard.
#
# Sits just after ActionDispatch::RemoteIp (so the client IP is resolved from
# Heroku's X-Forwarded-For) and before Rack::Attack (so throttled requests count).
# For POST /mcp it also parses the JSON-RPC body and response: method, tool name,
# arguments, client info, error flag and the tool's one-line summary.
#
# Logging must never break a request: any failure here is reported and swallowed.
class RequestLogger
  SKIP_PATHS = %w[/up /health/data].freeze
  SKIP_PREFIXES = %w[/admin].freeze
  MCP_PATH = "/mcp".freeze
  MAX_BODY_BYTES = 64 * 1024
  MAX_STRING = 255

  def initialize(app)
    @app = app
  end

  def call(env)
    path = env["PATH_INFO"].to_s.dup # the router mutates this string when dispatching to a mount
    return @app.call(env) if skip?(path)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rpc = mcp_post?(env) ? read_rpc(env) : nil
    status, headers, body = @app.call(env)

    if rpc
      body = collect(body)
      rpc.merge!(parse_response(body.first.to_s, rpc[:rpc_method]))
    end

    duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    record(env, path, status, duration_ms, rpc)
    [ status, headers, body ]
  end

  private

  def skip?(path)
    SKIP_PATHS.include?(path) || SKIP_PREFIXES.any? { |p| path.start_with?(p) }
  end

  def mcp_post?(env)
    env["REQUEST_METHOD"] == "POST" && env["PATH_INFO"] == MCP_PATH
  end

  # Reads the request body and puts a fresh copy back for the transport.
  def read_rpc(env)
    raw = env["rack.input"]&.read(MAX_BODY_BYTES + 1).to_s
    env["rack.input"] = StringIO.new(raw)
    message = JSON.parse(raw)
    message = message.first if message.is_a?(Array) # batches: log the first call
    return {} unless message.is_a?(Hash)

    params = message["params"].is_a?(Hash) ? message["params"] : {}
    rpc = { rpc_method: message["method"].to_s.first(MAX_STRING).presence,
            protocol_version: env["HTTP_MCP_PROTOCOL_VERSION"].presence }
    case message["method"]
    when "initialize"
      info = params["clientInfo"].is_a?(Hash) ? params["clientInfo"] : {}
      rpc[:client_name] = info["name"].to_s.first(MAX_STRING).presence
      rpc[:client_version] = info["version"].to_s.first(MAX_STRING).presence
      rpc[:protocol_version] = params["protocolVersion"].to_s.first(MAX_STRING).presence || rpc[:protocol_version]
    when "tools/call"
      rpc[:tool_name] = params["name"].to_s.first(MAX_STRING).presence
      rpc[:tool_arguments] = params["arguments"] if params["arguments"].is_a?(Hash)
    end
    rpc
  rescue JSON::ParserError
    { rpc_method: "(unparseable)" }
  end

  # Buffers a (small, JSON) response body so it can be inspected and replayed.
  def collect(body)
    parts = []
    body.each { |part| parts << part }
    [ parts.join ]
  ensure
    body.close if body.respond_to?(:close)
  end

  def parse_response(text, rpc_method)
    return {} if text.empty? || text.bytesize > 2_000_000

    message = JSON.parse(text)
    message = message.first if message.is_a?(Array)
    return {} unless message.is_a?(Hash)

    if message["error"].is_a?(Hash)
      { is_error: true, result_summary: message["error"]["message"].to_s.first(MAX_STRING).presence }
    elsif rpc_method == "tools/call" && message["result"].is_a?(Hash)
      first_text = Array(message["result"]["content"]).find { |c| c.is_a?(Hash) && c["type"] == "text" }
      { is_error: message["result"]["isError"] == true,
        result_summary: first_text&.dig("text").to_s.first(MAX_STRING).presence }
    else
      {}
    end
  rescue JSON::ParserError
    {}
  end

  def record(env, path, status, duration_ms, rpc)
    request = ActionDispatch::Request.new(env)
    attrs = {
      occurred_at: Time.current,
      kind: kind_for(path, status),
      http_method: request.request_method,
      path: path.first(MAX_STRING),
      status: status.to_i,
      duration_ms:,
      ip: request.remote_ip,
      user_agent: request.user_agent.to_s.first(MAX_STRING).presence,
      referer: request.referer.to_s.first(MAX_STRING).presence
    }
    attrs.merge!(rpc) if rpc
    if attrs[:rpc_method].present? && attrs[:rpc_method] != "initialize"
      attrs[:client_name], attrs[:client_version] = RequestLog.client_for(ip: attrs[:ip], user_agent: attrs[:user_agent])
    end
    attrs[:bot] = RequestLog.bot?(**attrs.slice(:user_agent, :client_name, :tool_name))
    RequestLog.insert(attrs)
  rescue StandardError => e
    Rails.error.report(e, handled: true, context: { request_logger: path })
  end

  def kind_for(path, status)
    if path == MCP_PATH then "mcp"
    elsif [ 404, 405 ].include?(status.to_i) then "not_found"
    elsif path == "/" then "page"
    else "other"
    end
  end
end
