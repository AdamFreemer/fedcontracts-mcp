FactoryBot.define do
  factory :request_log do
    occurred_at { 1.hour.ago }
    kind { "mcp" }
    http_method { "POST" }
    path { "/mcp" }
    status { 200 }
    duration_ms { 40 }
    ip { "203.0.113.5" }
    user_agent { "test-agent" }

    trait :tool_call do
      rpc_method { "tools/call" }
      tool_name { "search_awards" }
      tool_arguments { { "agency" => "DHS" } }
      result_summary { "3 awards" }
    end

    trait :page do
      kind { "page" }
      http_method { "GET" }
      path { "/" }
    end
  end
end
