# Open opportunities that may be the follow-on to a given award: same agency
# (award's toptier code == opportunities.agency_cgac) and NAICS, active, forward-looking
# notice types, ranked by how closely the notice title matches the award description.
# The mirror of OpenOpportunities' incumbent linking, from the award's side, held to
# the same standard: only notices clearing the similarity floor, each with its score
# and a confidence band, reposts of one notice collapsed to a single row, and notices
# whose response deadline has passed left out. Fuzzy: these are candidates, not
# certainties. Empty when nothing clears the floor.
class RelatedOpportunities
  MAX = 3
  FORWARD_TYPES = OpenOpportunities::NOTICE_TYPES.values_at(*OpenOpportunities::DEFAULT_TYPE_KEYS).freeze

  Related = Data.define(:opportunity, :similarity, :confidence)

  def self.for(award, limit: MAX, now: Time.current)
    cgac = award.awarding_agency.toptier_code
    return [] if cgac.blank? || award.naics_code.blank?

    sim = Opportunity.sanitize_sql_array([ "similarity(opportunities.title, ?)", award.description.to_s ])
    rows = Opportunity.where(agency_cgac: cgac, naics_code: award.naics_code, active: true)
                      .where("opportunities.response_deadline IS NULL OR opportunities.response_deadline >= ?", now)
                      .where("opportunities.notice_type IN (:t) OR (opportunities.notice_type IS NULL AND opportunities.base_type IN (:t))",
                             t: FORWARD_TYPES)
                      .where("opportunities.solicitation_number IS NULL OR opportunities.solicitation_number NOT IN (?)",
                             OpenOpportunities::EXCLUDED_SOLICITATIONS)
                      .where("#{sim} >= ?", OpenOpportunities::MODERATE_SIMILARITY)
                      .select("opportunities.*, #{sim} AS rel_similarity")
                      .order(Arel.sql("#{sim} DESC NULLS LAST"), posted_at: :desc)
                      .limit(limit * 5) # headroom to collapse reposts before capping
                      .to_a

    seen = Set.new
    rows.filter_map do |opp|
      key = opp.title.to_s.strip.downcase
      next if key.present? && !seen.add?(key) # same notice reposted under a new id

      similarity = opp.attributes["rel_similarity"].to_f.round(2)
      Related.new(opportunity: opp, similarity:, confidence: OpenOpportunities.title_band(similarity))
    end.first(limit)
  end
end
