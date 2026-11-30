FactoryBot.define do
  factory :opportunity do
    sequence(:notice_id) { |n| "notice-#{n}" }
    sequence(:title) { |n| "IT support services #{n}" } # distinct: same-title notices collapse as reposts
    notice_type { "Sources Sought" }
    base_type { "Sources Sought" }
    agency_cgac { "036" }
    agency_name { "VETERANS AFFAIRS, DEPARTMENT OF" }
    naics_code { "541512" }
    active { true }
    posted_at { 5.days.ago }
    ui_link { "https://sam.gov/opp/x/view" }
  end
end
