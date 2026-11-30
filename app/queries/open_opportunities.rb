# Open federal contract opportunities (SAM.gov notices) in our IT NAICS, each with
# the awards that may be the incumbent work it follows on from. The follow-on link is
# fuzzy by nature: a recompete carries a NEW solicitation number, so it cannot be
# matched exactly to the award it replaces. Candidates come from the same agency
# (opportunities.agency_cgac == agencies.toptier_code) and NAICS, with an incumbent
# contract ending within CANDIDATE_WINDOW_DAYS, and are ordered by evidence:
#   1. explicit references: the notice text names the award's PIID or its recipient;
#   2. notice-title similarity to the award description (pg_trgm).
# How few contracts are in that pool is reported separately (candidate_pool_size): a
# small pool is not, by itself, evidence that a contract is the incumbent.
#
# Notices are collapsed per procurement (reposts and amendments share an agency,
# sub-tier and title; the newest stands for the group, with notice_count), and by
# default only notices that can still be answered are listed (deadline not passed, or
# no deadline), because SAM's "active" flag stays on long after responses close.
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
  # In a pool this small, candidates below the title floor are still listed, labelled
  # agency_naics_only. Above it (VA has 1,000+), only title matches or explicit
  # references qualify.
  SHORTLIST_MAX = 5
  # Names shorter than this are too likely to appear by accident in notice text.
  MIN_NAME_LENGTH = 6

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

  # Keyword heuristics on notice text. They flag, never filter: a flag tells the
  # reader to check the notice before treating it as open competition.
  TEXT_FLAGS = {
    "sole_source_intent" => /\b(intends? to (award|negotiate|issue)|intent to (award|sole)|sole[- ]source|will be awarded to|non-?competitive|without (a )?competiti)/i,
    "superseded_or_cancelled" => /\b(superseded|cancell?ed|has been replaced|replaced by|refer to the (new|replacement))/i
  }.freeze

  # One procurement = same agency, sub-tier and (case-folded) title.
  PROCUREMENT_KEY = "opportunities.agency_cgac, COALESCE(opportunities.sub_tier, ''), " \
                    "COALESCE(LOWER(opportunities.title), opportunities.notice_id)".freeze

  # Recipient name without a trailing legal suffix, reduced to space-separated words
  # and padded, so it matches notice text only as whole words ("ANALYTICA" must not
  # match "analytical").
  RECIPIENT_NAME_SQL = "TRIM(regexp_replace(UPPER(regexp_replace(recipients.name, " \
                       "'[,.]?\\s+(LLC|L\\.L\\.C\\.|INC|INCORPORATED|CORP|CORPORATION|CO|COMPANY|LTD|LP|LLP|PLLC)\\.?$', '', 'i')), " \
                       "'[^A-Z0-9]+', ' ', 'g'))".freeze
  PIID_SQL = "UPPER(regexp_replace(COALESCE(awards.piid, ''), '[^A-Za-z0-9]', '', 'g'))".freeze

  Candidate = Data.define(:award, :confidence, :reason, :similarity)
  Item = Data.define(:opportunity, :candidates, :candidate_pool_size, :status, :notice_count, :text_flags)
  Result = Data.define(:items, :total_count, :matched_agencies, :sub_agency_scope)

  def self.status_for(opportunity, now)
    return "no_deadline" if opportunity.response_deadline.nil?

    opportunity.response_deadline < now ? "response_closed" : "open"
  end

  def self.text_flags_for(opportunity)
    text = "#{opportunity.title} #{opportunity.description}"
    TEXT_FLAGS.filter_map { |flag, pattern| flag if text.match?(pattern) }
  end

  def self.title_band(similarity)
    similarity >= CLOSE_SIMILARITY ? "close_title_match" : "weak_title_match"
  end

  MAX_KEYWORD_TERMS = 6

  def initialize(agency: nil, keyword: nil, naics_code: nil, set_aside: nil, notice_type: nil, due_within_days: nil,
                 include_inactive: false, include_closed: false, limit: nil, offset: nil,
                 today: Date.current, now: Time.current)
    @agency = AgencyFilter.new(agency)
    @keyword_terms = keyword.to_s.split.first(MAX_KEYWORD_TERMS)
    @naics_code = naics_code.to_s.strip.presence
    @set_aside = set_aside.to_s.strip.presence
    @notice_type = notice_type.to_s.strip.presence
    @due_within_days = due_within_days.nil? ? nil : QueryLimits.days(due_within_days, default: 30)
    @include_inactive = include_inactive
    @include_closed = include_closed
    @limit = QueryLimits.limit(limit)
    @offset = QueryLimits.offset(offset)
    @today = today
    @now = now
  end

  # True when an agency was given but matched no department (so we return nothing).
  def unmatched_agency?
    !@agency.blank? && @agency.department_toptier_codes.empty?
  end

  def call
    scope = answerable(per_procurement(base_scope))
    page = scope.order(order_sql).offset(@offset).limit(@limit).to_a
    items = page.map { |opp| item(opp) }
    Result.new(items:, total_count: scope.count, matched_agencies: @agency.matched_names,
               sub_agency_scope: @agency.sub_agency_only_names.any?)
  end

  private

  # Confidence values that are only weak lexical evidence.
  WEAK_CONFIDENCES = %w[weak_title_match agency_naics_only].freeze

  def item(opp)
    candidates, pool_size = candidates_for(opp)
    flags = self.class.text_flags_for(opp)
    Item.new(opportunity: opp, candidates: prune_weak(candidates, flags), candidate_pool_size: pool_size,
             status: self.class.status_for(opp, @now),
             notice_count: opp.attributes["notice_count"].to_i.clamp(1..),
             text_flags: flags)
  end

  # When the notice itself names the awardee (an explicit reference) or says it will
  # award sole-source, weak title matches are noise beside it: a reader shouldn't be
  # handed three unrelated companies next to the one the notice names.
  def prune_weak(candidates, flags)
    named = candidates.any? { |c| %w[piid_in_notice named_in_notice].include?(c.confidence) }
    return candidates unless named || flags.include?("sole_source_intent")

    candidates.reject { |c| WEAK_CONFIDENCES.include?(c.confidence) }
  end

  def base_scope
    scope = Opportunity.all
    scope = scope.where(active: true) unless @include_inactive
    scope = scope.where(naics_code: @naics_code) if @naics_code
    scope = apply_keyword(scope)
    scope = apply_agency(scope)
    # Drop the GSA MAS vehicle but keep the many notices with no solicitation number
    # (a plain NOT IN would discard NULLs).
    scope = scope.where("opportunities.solicitation_number IS NULL OR opportunities.solicitation_number NOT IN (?)",
                        EXCLUDED_SOLICITATIONS)
    apply_set_aside(apply_notice_types(scope))
  end

  # Every term must appear (case-insensitive) in the title, the stored notice text, or
  # the solicitation number, so a notice can be found by name or by number.
  def apply_keyword(scope)
    @keyword_terms.reduce(scope) do |s, term|
      pattern = "%#{Opportunity.sanitize_sql_like(term)}%"
      s.where("opportunities.title ILIKE :p OR opportunities.description ILIKE :p OR opportunities.solicitation_number ILIKE :p",
              p: pattern)
    end
  end

  # Departments match on the notice's agency code. A sub-agency ("USCIS") resolves to
  # its parent department, then narrows on SAM's sub-tier, which spells the name
  # differently ("US CITIZENSHIP AND IMMIGRATION SERVICES"), so both sides drop
  # everything but letters and digits.
  def apply_agency(scope)
    return scope if @agency.blank?

    scope = scope.where(agency_cgac: @agency.department_toptier_codes)
    sub_names = @agency.sub_agency_only_names
    return scope if sub_names.empty?

    normalized = sub_names.map { |n| self.class.normalize_sub_tier(n) }
    scope.where("regexp_replace(regexp_replace(UPPER(COALESCE(opportunities.sub_tier, '')), '\\mDEPT\\M', 'DEPARTMENT', 'g'), " \
                "'[^A-Z0-9]', '', 'g') IN (?)", normalized)
  end

  # Awards say "Department of the Navy", SAM says "DEPT OF THE NAVY": expand DEPT and
  # keep only letters and digits so both spellings compare equal.
  def self.normalize_sub_tier(name)
    name.upcase.gsub(/\bDEPT\b/, "DEPARTMENT").gsub(/[^A-Z0-9]/, "")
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

  # Collapse reposts and amendments of one procurement into its newest notice,
  # carrying how many notices the group had.
  def per_procurement(scope)
    ranked = scope.select("opportunities.*, COUNT(*) OVER (PARTITION BY #{PROCUREMENT_KEY}) AS notice_count, " \
                          "ROW_NUMBER() OVER (PARTITION BY #{PROCUREMENT_KEY} " \
                          "ORDER BY opportunities.posted_at DESC NULLS LAST, opportunities.id DESC) AS version_rank")
    Opportunity.from(ranked, :opportunities).where("opportunities.version_rank = 1")
  end

  # By default, only notices that can still be answered. The newest notice of each
  # procurement decides, since amendments are what move deadlines.
  def answerable(scope)
    scope = scope.where("opportunities.response_deadline IS NULL OR opportunities.response_deadline >= ?", @now) unless @include_closed
    return scope if @due_within_days.nil?

    scope.where(response_deadline: @now..(@today + @due_within_days).end_of_day)
  end

  def order_sql
    if @due_within_days
      Arel.sql("opportunities.response_deadline ASC NULLS LAST")
    else
      Arel.sql("opportunities.posted_at DESC NULLS LAST")
    end
  end

  # Returns [candidates, pool_size]. Explicit references first, then title matches.
  def candidates_for(opp)
    return [ [], 0 ] if opp.naics_code.blank? || opp.agency_cgac.blank?

    pool = Award.joins(:awarding_agency, :recipient).includes(:recipient, :awarding_agency)
                .where(agencies: { toptier_code: opp.agency_cgac }, naics_code: opp.naics_code)
                .where("COALESCE(awards.potential_end_date, awards.end_date) BETWEEN ? AND ?",
                       @today, @today + CANDIDATE_WINDOW_DAYS)
    pool_size = pool.count
    return [ [], 0 ] if pool_size.zero?

    sim = Award.sanitize_sql_array([ "similarity(awards.description, ?)", opp.title.to_s ])
    explicit = explicit_references(pool, opp, sim)
    titled = title_matches(pool.where.not(id: explicit.map(&:id)), opp.title.to_s, pool_size, MAX_CANDIDATES - explicit.size)
    candidates = (explicit + titled).map { |award| candidate(award, pool_size) }
    [ candidates, pool_size ]
  end

  # Awards whose PIID or recipient name appears in the notice text: the strongest
  # evidence available without reading attachments.
  def explicit_references(pool, opp, sim)
    text = "#{opp.title} #{opp.description}".upcase
    return [] if opp.description.blank?

    compact = text.gsub(/[^A-Z0-9]/, "")
    words = " #{text.gsub(/[^A-Z0-9]+/, ' ').strip} "
    # Named binds: the regex literals contain "?", which positional binds would misread.
    piid_hit = Award.sanitize_sql_array([ "(length(#{PIID_SQL}) >= 8 AND strpos(:compact, #{PIID_SQL}) > 0)", { compact: } ])
    name_hit = Award.sanitize_sql_array(
      [ "(length(#{RECIPIENT_NAME_SQL}) >= :min AND strpos(:words, ' ' || #{RECIPIENT_NAME_SQL} || ' ') > 0)",
        { min: MIN_NAME_LENGTH, words: } ]
    )
    pool.where("#{piid_hit} OR #{name_hit}")
        .select("awards.*, #{sim} AS title_similarity, #{piid_hit} AS piid_hit, true AS explicit_hit")
        .order(Arel.sql("#{piid_hit} DESC, #{sim} DESC NULLS LAST"), amount: :desc, id: :asc)
        .limit(MAX_CANDIDATES).to_a
  end

  # The notice title is bound as a parameter in each clause, never interpolated.
  def title_matches(pool, title, pool_size, room)
    return [] if room <= 0

    ranked = pool.select(Award.sanitize_sql_array([ "awards.*, similarity(awards.description, ?) AS title_similarity", title ]))
    ranked = ranked.where("similarity(awards.description, ?) >= ?", title, MODERATE_SIMILARITY) if pool_size > SHORTLIST_MAX
    ranked.order(Arel.sql(Award.sanitize_sql_array([ "similarity(awards.description, ?) DESC NULLS LAST", title ])),
                 amount: :desc, id: :asc).limit(room).to_a
  end

  def candidate(award, pool_size)
    similarity = award.attributes["title_similarity"].to_f
    confidence = confidence(award, similarity)
    Candidate.new(award:, similarity: similarity.round(2), confidence:, reason: reason(award, confidence, pool_size))
  end

  # Confidence reflects evidence about this award, never how few awards there are.
  def confidence(award, similarity)
    if award.attributes["explicit_hit"]
      award.attributes["piid_hit"] ? "piid_in_notice" : "named_in_notice"
    elsif similarity >= MODERATE_SIMILARITY
      self.class.title_band(similarity)
    else
      "agency_naics_only"
    end
  end

  def reason(award, confidence, pool_size)
    final_end = [ award.end_date, award.potential_end_date ].compact.max
    pool = "one of #{pool_size} contract#{'s' unless pool_size == 1} in this agency and NAICS ending by " \
           "#{(@today + CANDIDATE_WINDOW_DAYS).iso8601}"
    evidence =
      case confidence
      when "piid_in_notice" then "The notice text cites this contract's PIID (#{award.piid})."
      when "named_in_notice" then "The notice text names this contractor (#{award.recipient.name})."
      when "close_title_match" then "The notice title closely matches this contract's description."
      when "weak_title_match" then "The notice title loosely matches this contract's description."
      else "No title or text evidence; listed only because few contracts share this agency and NAICS."
      end
    "#{evidence} Ends #{final_end&.iso8601}; #{pool}. Unverified: confirm from the notice (sam_url) before relying on it."
  end
end
