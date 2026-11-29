module Tools
  class OpenOpportunities < Base
    tool_name "open_opportunities"
    title "Open opportunities with likely incumbents"
    description <<~TEXT
      Open federal IT/software contract opportunities from SAM.gov (sources sought,
      presolicitations, and solicitations), each with the awards that look like the incumbent work it
      may be a follow-on to. This is the forward-looking companion to expiring_contracts: that tool
      shows contracts ending; this one shows the notices that may replace them, and who holds the work now.

      Each opportunity carries up to 3 likely_incumbents. The follow-on link is fuzzy by design:
      a recompete is issued under a NEW solicitation number, so it can never be matched exactly to the
      contract it replaces. Candidates are the awards in the SAME agency and NAICS whose contract ends
      within ~18 months, ranked by how closely the notice title matches the award's description. Each has a
      confidence:
      - sole_incumbent: the only contract in that agency and NAICS ending in the window. Strong.
      - one_of_N: one of N such contracts. Treat as a shortlist, not an answer.
      Candidates are candidates, never certainties: same agency and NAICS can surface an unrelated company.
      When it matters, confirm from the notice text (the description field, or sam_url for the full notice,
      which often names the incumbent or predecessor contract) or a quick web search before stating who holds it.

      Defaults to forward-looking notice types (sources sought, presolicitation, solicitation, combined
      synopsis). The GSA Multiple Award Schedule vehicle is excluded (it is a standing vehicle, not a
      discrete opportunity). agency matches at the department level via the notice's agency code (use DHS,
      VA, HHS, not a sub-agency acronym). Data is SAM's active-notice snapshot as of the last sync.
    TEXT
    input_schema(
      type: "object",
      properties: {
        agency: { type: "string", maxLength: 100, description: "Department abbreviation or name fragment (DHS, VA, HHS); matches at department level" },
        naics_code: { type: "string", pattern: "^[0-9]{5,6}$", description: "NAICS code, e.g. 541512" },
        set_aside: { type: "string", pattern: "^[A-Za-z0-9_]{1,20}$",
                     description: "Set-aside code (SBA, 8A, HZC, SDVOSBC, WOSB, ...) or small_business for any small-business set-aside" },
        notice_type: { type: "string", enum: %w[sources_sought presolicitation solicitation combined award special justification],
                       description: "Limit to one notice type (default: sources_sought, presolicitation, solicitation, combined)" },
        due_within_days: { type: "integer", minimum: 1, maximum: 365, description: "Only notices whose response deadline is within this many days" },
        include_inactive: { type: "boolean", description: "Include notices SAM has archived (default false)" },
        limit: { type: "integer", minimum: 1, maximum: 50, description: "Max opportunities to return (default 25)" },
        offset: { type: "integer", minimum: 0, maximum: 10_000, description: "Skip this many (paging; use next_offset from the previous response)" }
      },
      additionalProperties: false
    )
    annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

    def self.call(agency: nil, naics_code: nil, set_aside: nil, notice_type: nil, due_within_days: nil,
                  include_inactive: false, limit: nil, offset: nil, server_context: nil)
      query = ::OpenOpportunities.new(agency:, naics_code:, set_aside:, notice_type:, due_within_days:,
                                      include_inactive:, limit:, offset:)
      return unmatched_agency(agency) if query.unmatched_agency?

      result = query.call
      start = offset.to_i
      next_offset = start + result.items.size if start + result.items.size < result.total_count
      opportunities = result.items.map do |item|
        opportunity_json(item.opportunity).merge(likely_incumbents: item.candidates.map { |c| candidate_json(c) })
      end
      with_candidates = opportunities.count { |o| o[:likely_incumbents].any? }
      summary = "#{result.total_count} open opportunit#{result.total_count == 1 ? 'y' : 'ies'}" \
                "#{agency_note(result)}; showing #{opportunities.size}#{" from offset #{start}" if start.positive?}, " \
                "#{with_candidates} with a likely incumbent#{", more with offset #{next_offset}" if next_offset}."
      respond(summary, { total_count: result.total_count, returned: opportunities.size, offset: start, next_offset:,
                         matched_agencies: result.matched_agencies, opportunities: })
    end
  end
end
