# Open opportunities that may be the follow-on to a given award: same agency
# (award's toptier code == opportunities.agency_cgac) and NAICS, active, forward-looking
# notice types, ranked by how closely the notice title matches the award description.
# The mirror of OpenOpportunities' incumbent linking, from the award's side. Fuzzy:
# these are candidates, not certainties.
class RelatedOpportunities
  MAX = 3
  FORWARD_TYPES = OpenOpportunities::NOTICE_TYPES.values_at(*OpenOpportunities::DEFAULT_TYPE_KEYS).freeze

  def self.for(award, limit: MAX)
    cgac = award.awarding_agency.toptier_code
    return [] if cgac.blank? || award.naics_code.blank?

    sim = Opportunity.sanitize_sql_array([ "similarity(opportunities.title, ?)", award.description.to_s ])
    Opportunity.where(agency_cgac: cgac, naics_code: award.naics_code, active: true)
               .where("opportunities.notice_type IN (:t) OR (opportunities.notice_type IS NULL AND opportunities.base_type IN (:t))",
                      t: FORWARD_TYPES)
               .where("opportunities.solicitation_number IS NULL OR opportunities.solicitation_number NOT IN (?)",
                      OpenOpportunities::EXCLUDED_SOLICITATIONS)
               .order(Arel.sql("#{sim} DESC NULLS LAST"), posted_at: :desc)
               .limit(limit)
               .to_a
  end
end
