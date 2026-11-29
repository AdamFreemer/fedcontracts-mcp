# Open federal contract opportunities (SAM.gov notices) in our IT NAICS, each with
# the awards that look like the incumbent work it may follow on from. The follow-on
# link is fuzzy by nature: a recompete carries a NEW solicitation number, so it
# cannot be matched exactly to the award it replaces. We match on what is stable:
#   same agency (opportunities.agency_cgac == agencies.toptier_code, an exact join),
#   same NAICS, and an incumbent contract ending within CANDIDATE_WINDOW_DAYS.
# Candidates are ranked by how closely the notice title matches the award
# description (pg_trgm), then by size, and are always presented as candidates with a
# confidence, never as certainties.
class OpenOpportunities
  CANDIDATE_WINDOW_DAYS = 548  # ~18 months: a recompete is floated well before the incumbent ends
  MAX_CANDIDATES = 3
  # Title-match bands (pg_trgm similarity of notice title vs award description).
  # Calibrated against real data: genuinely on-topic matches land ~0.35+ (e.g. a
  # "Clinical Monitoring Software" notice vs its incumbent at 0.41); 0.2-0.35 is a
  # loose lexical overlap, not a confident link; below 0.2 is near-random noise
  # (an unrelated title still shares common trigrams) and is dropped.
  CLOSE_SIMILARITY = 0.35
  MODERATE_SIMILARITY = 0.2
  # When this few contracts in the agency+NAICS end in the window, the pool itself is
  # a usable shortlist. Above it (e.g. VA with 1,000+), only real title matches qualify.
  SHORTLIST_MAX = 5

  # GSA Multiple Award Schedule: one open-ended vehicle, not a discrete opportunity.
  # It dominates exact matching (97% of matches in testing) and is noise here.
  EXCLUDED_SOLICITATIONS = %w[47QSMD20R0001].freeze

  NOTICE_TYPES = {
    "sources_sought" => "Sources Sought",
    "presolicitation" => "Presolicitation",
    "solicitation" => "Solicitation",
    "combined" => "Combined Synopsis/Solicitation",
    "award" => "Award Notice",
    "special" => "Special Notice",
    "justification" => "Justification"
  }.freeze
  # Forward-looking signals by default; award/special/justification are not recompete signals.
  DEFAULT_TYPE_KEYS = %w[sources_sought presolicitation solicitation combined].freeze

  SMALL_BUSINESS_CODES = %w[SBA SBP 8A 8AN HZC HZS SDVOSBC SDVOSBS WOSB WOSBSS EDWOSB ISBEE].freeze

  Candidate = Data.define(:award, :confidence, :reason, :similarity)
  Item = Data.define(:opportunity, :candidates)
  Result = Data.define(:items, :total_count, :matched_agencies)

  def initialize(agency: nil, naics_code: nil, set_aside: nil, notice_type: nil, due_within_days: nil,
                 include_inactive: false, limit: nil, offset: nil, today: Date.current)
    @agency = AgencyFilter.new(agency)
    @naics_code = naics_code.to_s.strip.presence
    @set_aside = set_aside.to_s.strip.presence
    @notice_type = notice_type.to_s.strip.presence
    @due_within_days = due_within_days.nil? ? nil : QueryLimits.days(due_within_days, default: 30)
    @include_inactive = include_inactive
    @limit = QueryLimits.limit(limit)
    @offset = QueryLimits.offset(offset)
    @today = today
  end

  # True when an agency was given but matched no toptier code (so we return nothing).
  def unmatched_agency?
    !@agency.blank? && @agency.matched_toptier_codes.empty?
  end

  def call
    scope = filtered_scope
    page = scope.order(order_sql).offset(@offset).limit(@limit).to_a
    items = page.map { |opp| Item.new(opportunity: opp, candidates: candidates_for(opp)) }
    Result.new(items:, total_count: scope.count, matched_agencies: @agency.matched_names)
  end

  private

  def filtered_scope
    scope = Opportunity.all
    scope = scope.where(active: true) unless @include_inactive
    scope = scope.where(naics_code: @naics_code) if @naics_code
    scope = scope.where(agency_cgac: @agency.matched_toptier_codes) unless @agency.blank?
    # Drop the GSA MAS vehicle but keep the many notices with no solicitation number
    # (a plain NOT IN would discard NULLs).
    scope = scope.where("opportunities.solicitation_number IS NULL OR opportunities.solicitation_number NOT IN (?)",
                        EXCLUDED_SOLICITATIONS)
    scope = apply_notice_types(scope)
    scope = apply_set_aside(scope)
    scope = apply_due_window(scope)
    scope
  end

  # Gate on notice_type (the notice's current lifecycle state): a notice awarded
  # under a combined-synopsis base reads base_type "Combined Synopsis/Solicitation"
  # but notice_type "Award Notice", and must not count as open. Fall back to
  # base_type only when notice_type is absent.
  def apply_notice_types(scope)
    keys = @notice_type ? [ @notice_type ] : DEFAULT_TYPE_KEYS
    labels = keys.filter_map { |k| NOTICE_TYPES[k] }
    return scope if labels.empty?

    scope.where("opportunities.notice_type IN (:t) OR (opportunities.notice_type IS NULL AND opportunities.base_type IN (:t))",
                t: labels)
  end

  def apply_set_aside(scope)
    return scope unless @set_aside

    codes = @set_aside.casecmp("small_business").zero? ? SMALL_BUSINESS_CODES : [ @set_aside.upcase ]
    scope.where("UPPER(opportunities.set_aside_code) IN (?)", codes)
  end

  def apply_due_window(scope)
    return scope if @due_within_days.nil?

    scope.where(response_deadline: @today.beginning_of_day..(@today + @due_within_days).end_of_day)
  end

  def order_sql
    if @due_within_days
      Arel.sql("opportunities.response_deadline ASC NULLS LAST")
    else
      Arel.sql("opportunities.posted_at DESC NULLS LAST")
    end
  end

  # Awards in the same agency and NAICS whose last end date lands in the window.
  # A small pool is returned as a shortlist; a large pool is filtered to real title
  # matches, so a high-volume agency doesn't surface three near-random "incumbents".
  def candidates_for(opp)
    return [] if opp.naics_code.blank? || opp.agency_cgac.blank?

    sim = Award.sanitize_sql_array([ "similarity(awards.description, ?)", opp.title.to_s ])
    pool = Award.joins(:awarding_agency).includes(:recipient, :awarding_agency)
                .where(agencies: { toptier_code: opp.agency_cgac }, naics_code: opp.naics_code)
                .where("COALESCE(awards.potential_end_date, awards.end_date) BETWEEN ? AND ?",
                       @today, @today + CANDIDATE_WINDOW_DAYS)
    total = pool.count
    return [] if total.zero?

    ranked = pool.select("awards.*, #{sim} AS title_similarity")
    ranked = ranked.where("#{sim} >= ?", MODERATE_SIMILARITY) if total > SHORTLIST_MAX
    ranked.order(Arel.sql("#{sim} DESC NULLS LAST"), amount: :desc, id: :asc)
          .limit(MAX_CANDIDATES)
          .map { |award| candidate(award, total) }
  end

  def candidate(award, total)
    similarity = award.attributes["title_similarity"].to_f
    Candidate.new(award:, similarity: similarity.round(2),
                  confidence: confidence(total, similarity), reason: reason(award, total, similarity))
  end

  # Confidence is deliberately modest: small pools are labelled by pool size (the
  # pool itself is the evidence); large pools are labelled by title-match strength,
  # never higher than the trigram score warrants.
  def self.title_band(similarity)
    similarity >= CLOSE_SIMILARITY ? "close_title_match" : "weak_title_match"
  end

  def self.confidence(total, similarity)
    if total <= SHORTLIST_MAX
      total == 1 ? "sole_incumbent" : "shortlist_of_#{total}"
    else
      title_band(similarity)
    end
  end

  def confidence(total, similarity) = self.class.confidence(total, similarity)

  def reason(award, total, similarity)
    final_end = [ award.end_date, award.potential_end_date ].compact.max
    parts = [ "Same agency and NAICS #{award.naics_code}; this contract ends #{final_end&.iso8601}." ]
    if total <= SHORTLIST_MAX
      parts << (total == 1 ? "The only contract in this agency and NAICS ending in the window." \
                           : "One of #{total} such contracts ending in the window.")
    else
      strength = similarity >= CLOSE_SIMILARITY ? "a close title match" : "a loose title match"
      parts << "#{strength.capitalize} among #{total} contracts in this agency and NAICS ending in the window."
      parts << "Ranked by notice-title similarity only; confirm from the notice text (sam_url) or a quick search before relying on it."
    end
    parts.join(" ")
  end
end
