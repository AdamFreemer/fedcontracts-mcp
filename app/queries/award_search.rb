# Awards signed in the last `days` days matching optional filters, newest first.
# naics_code matches as a prefix ("54151" covers 541511-541519); offset pages past the limit.
# set_aside, max_offers, vehicle, and work_type are CaptureFilter inputs.
#
# When the keyword is a contract number (PIID) that exists in the data, it is a
# lookup, not a text search: those awards are returned whenever they were signed
# (the days window is ignored), with the other filters still applied. A PIID can
# repeat under different parent vehicles, so a lookup may return several awards.
class AwardSearch
  DEFAULT_DAYS = 90
  MIN_PIID_LENGTH = 8

  Result = Data.define(:awards, :total_count, :matched_agencies, :piid_lookup)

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
      matched_agencies: @agency.matched_names,
      piid_lookup: piid_lookup?
    )
  end

  private

  # The keyword as typed and with punctuation removed ("36C10B22-N-10070023").
  def piid_forms
    @piid_forms ||= [ @keyword.upcase, @keyword.upcase.gsub(/[^A-Z0-9]/, "") ].uniq
  end

  def piid_lookup?
    return @piid_lookup if defined?(@piid_lookup)

    @piid_lookup = !@keyword.match?(/\s/) && piid_forms.last.length >= MIN_PIID_LENGTH &&
                   Award.where("UPPER(awards.piid) IN (?)", piid_forms).exists?
  end

  def filtered_scope
    scope =
      if piid_lookup?
        Award.where("UPPER(awards.piid) IN (?)", piid_forms)
      else
        s = Award.where(action_date: (@today - @days)..@today)
        @keyword.empty? ? s : s.where("awards.description ILIKE ?", "%#{Award.sanitize_sql_like(@keyword)}%")
      end
    scope = scope.where("awards.naics_code LIKE ?", "#{Award.sanitize_sql_like(@naics_code)}%") unless @naics_code.empty?
    scope = scope.where(place_of_performance_state: @state) unless @state.empty?
    scope = scope.where(amount: BigDecimal(@min_amount.to_s)..) if @min_amount.present?
    @agency.apply(@capture.apply(scope))
  end
end
