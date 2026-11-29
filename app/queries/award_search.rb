# Awards signed in the last `days` days matching optional filters, newest first.
# naics_code matches as a prefix ("54151" covers 541511-541519); offset pages past the limit.
# set_aside, max_offers, vehicle, and work_type are CaptureFilter inputs.
class AwardSearch
  DEFAULT_DAYS = 90

  Result = Data.define(:awards, :total_count, :matched_agencies)

  def initialize(keyword: nil, agency: nil, naics_code: nil, state: nil, min_amount: nil,
                 set_aside: nil, max_offers: nil, vehicle: nil, work_type: nil, days: nil, limit: nil, offset: nil, today: Date.current)
    @keyword = keyword.to_s.strip
    @agency = AgencyFilter.new(agency)
    @naics_code = naics_code.to_s.strip
    @state = state.to_s.strip.upcase
    @min_amount = min_amount
    @capture = CaptureFilter.new(set_aside:, max_offers:, vehicle:, work_type:)
    @days = QueryLimits.days(days, default: DEFAULT_DAYS)
    @limit = QueryLimits.limit(limit)
    @offset = QueryLimits.offset(offset)
    @today = today
  end

  def call
    scope = filtered_scope
    Result.new(
      awards: scope.includes(:recipient, :awarding_agency).order(action_date: :desc, amount: :desc, id: :desc).offset(@offset).limit(@limit).to_a,
      total_count: scope.count,
      matched_agencies: @agency.matched_names
    )
  end

  private

  def filtered_scope
    scope = Award.where(action_date: (@today - @days)..@today)
    scope = scope.where("awards.description ILIKE ?", "%#{Award.sanitize_sql_like(@keyword)}%") unless @keyword.empty?
    scope = scope.where("awards.naics_code LIKE ?", "#{Award.sanitize_sql_like(@naics_code)}%") unless @naics_code.empty?
    scope = scope.where(place_of_performance_state: @state) unless @state.empty?
    scope = scope.where(amount: BigDecimal(@min_amount.to_s)..) if @min_amount.present?
    @agency.apply(@capture.apply(scope))
  end
end
