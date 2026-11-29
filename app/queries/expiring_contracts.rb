# Contracts with an end date in a window of `within_days` days that starts
# `starting_in_days` from today (default 0), with the incumbent. offset pages past the limit.
#
# Two end dates matter: `end_date` (current period of performance) and
# `potential_end_date` (if every option is exercised, filled by EndDateSync from bulk downloads).
# Each result is labeled:
#   final_period       - the contract's last possible end falls in the window: likely recompete
#   options_remaining  - the current period ends in the window but options can extend it: likely renewal
#   unknown            - option status not loaded yet (the end-date sync has not covered this award)
# set_aside, max_offers, vehicle, and work_type are CaptureFilter inputs.
class ExpiringContracts
  DEFAULT_WITHIN_DAYS = 180
  STATUSES = %w[final_period options_remaining unknown].freeze

  Item = Data.define(:award, :status, :final_end_date)
  # unchecked_count: contracts in the window (before recompete_only) whose option status is unknown.
  Result = Data.define(:items, :total_count, :unchecked_count, :matched_agencies, :window_start, :window_end) do
    def awards = items.map(&:award)
  end

  # Date of the event that puts the award in the window: the current end if it's
  # in the window or later, otherwise the potential end (current period ends first).
  EVENT_DATE_SQL = "CASE WHEN awards.end_date >= :start THEN awards.end_date ELSE awards.potential_end_date END".freeze
  FINAL_END_SQL = "GREATEST(awards.end_date, COALESCE(awards.potential_end_date, awards.end_date))".freeze

  def initialize(agency: nil, within_days: nil, starting_in_days: nil, min_amount: nil, recompete_only: false,
                 set_aside: nil, max_offers: nil, vehicle: nil, work_type: nil, limit: nil, offset: nil, today: Date.current)
    @agency = AgencyFilter.new(agency)
    @within_days = QueryLimits.days(within_days, default: DEFAULT_WITHIN_DAYS)
    @starting_in_days = QueryLimits.start_days(starting_in_days)
    @min_amount = min_amount
    @recompete_only = recompete_only
    @capture = CaptureFilter.new(set_aside:, max_offers:, vehicle:, work_type:)
    @limit = QueryLimits.limit(limit)
    @offset = QueryLimits.offset(offset)
    @today = today
  end

  def call
    base = base_scope
    scope = @recompete_only ? recompete_filter(base) : base
    awards = scope.includes(:recipient, :awarding_agency)
                  .order(Arel.sql(Award.sanitize_sql_array([ "#{EVENT_DATE_SQL} ASC", { start: window.begin } ])), amount: :desc, id: :asc)
                  .offset(@offset).limit(@limit).to_a
    Result.new(items: awards.map { |a| item(a) }, total_count: scope.count,
               unchecked_count: base.where(details_checked_at: nil).count, matched_agencies: @agency.matched_names,
               window_start: window.begin, window_end: window.end)
  end

  private

  def window
    start = @today + @starting_in_days
    start..(start + @within_days)
  end

  def base_scope
    scope = Award.where(end_date: window)
                 .or(Award.where(potential_end_date: window).where("awards.potential_end_date >= awards.end_date"))
    scope = scope.where(amount: BigDecimal(@min_amount.to_s)..) if @min_amount.present?
    @agency.apply(@capture.apply(scope))
  end

  def recompete_filter(scope)
    scope.where.not(details_checked_at: nil).where("#{FINAL_END_SQL} BETWEEN ? AND ?", window.begin, window.end)
  end

  def item(award)
    final_end = [ award.end_date, award.potential_end_date ].compact.max
    status =
      if award.details_checked_at.nil? then "unknown"
      elsif final_end <= window.end then "final_period"
      else "options_remaining"
      end
    Item.new(award:, status:, final_end_date: final_end)
  end
end
