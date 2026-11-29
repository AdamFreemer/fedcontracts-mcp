# Capture filters on fields from the bulk contract CSV (filled by EndDateSync):
#   set_aside  - a type_of_set_aside_code ("SBA", "8A"), or "small_business" for every
#                small-business set-aside code below
#   max_offers - at most this many offers received; awards with no reported count are excluded
#   vehicle    - parent IDV PIID prefix ("47QTCA" matches orders under any IDV starting with it)
#   work_type  - "services" or "products", from the PSC code (services codes start with a
#                letter, products with a digit); filled on every award
# On task orders the set-aside is often recorded on the parent IDV, not the order, so a
# set_aside filter can miss orders placed under a set-aside vehicle.
class CaptureFilter
  SMALL_BUSINESS = "small_business".freeze
  WORK_TYPES = { "services" => "^[A-Z]", "products" => "^[0-9]" }.freeze
  # FPDS type_of_set_aside codes that restrict bidding to small businesses (FPDS data
  # dictionary; the 2026-11 sample shows SBA, 8A, 8AN and NONE). Not included: NONE,
  # HBCU/MI (HMT, HMP), and Buy Indian / Indian Economic Enterprise (BI, IEE), which do
  # not require small size.
  SMALL_BUSINESS_SET_ASIDES = %w[
    SBA SBP RSB ESB VSB
    8A 8AN
    HZC HZS
    SDVOSBC SDVOSBS
    WOSB WOSBSS EDWOSB EDWOSBSS
    VSA VSS
    ISBEE
  ].freeze

  def initialize(set_aside: nil, max_offers: nil, vehicle: nil, work_type: nil)
    @set_aside = set_aside.to_s.strip
    @max_offers = QueryLimits.offers(max_offers)
    @vehicle = vehicle.to_s.strip.upcase
    @work_type_pattern = WORK_TYPES[work_type.to_s.strip.downcase]
  end

  def apply(scope)
    scope = scope.where(set_aside_code: set_aside_codes) unless @set_aside.empty?
    scope = scope.where(offers_received: ..@max_offers) if @max_offers
    scope = scope.where("awards.parent_idv_piid LIKE ?", "#{Award.sanitize_sql_like(@vehicle)}%") unless @vehicle.empty?
    scope = scope.where("awards.psc_code ~ ?", @work_type_pattern) if @work_type_pattern
    scope
  end

  private

  def set_aside_codes
    @set_aside.casecmp?(SMALL_BUSINESS) ? SMALL_BUSINESS_SET_ASIDES : @set_aside.upcase
  end
end
