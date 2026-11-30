module Tools
  class SearchAwards < Base
    tool_name "search_awards"
    title "Search contract awards"
    description <<~TEXT
      Search federal IT/software contract awards signed in the last N days (default 90),
      newest first. The window filters on signing date, so to find a long-running contract
      by name (signed years ago, still active) set days up to 3650. Use it to answer "who won what" questions, e.g. "Which companies won DHS
      cloud contracts this quarter?" or "Find awards mentioning Login.gov at GSA".

      Contract number lookup: put a PIID in keyword (e.g. "36C10B23F0328"; dashes optional) to
      fetch that award directly, whenever it was signed; the days window is ignored. The same
      order number can exist under different parent vehicles, so a lookup can return several
      awards: compare parent_idv_piid, recipient and agency before picking one. matched_by
      in the response says "piid" for a lookup and "description" otherwise.

      Filters (all optional, combined with AND):
      - keyword: a PIID (see above), or a case-insensitive substring of the award description. Descriptions are
        short and written by contracting officers: they name the program or mission
        ("VA.gov platform", "modernization", "DevSecOps"), almost never languages or
        frameworks ("Ruby", "React" find little or nothing). For software development
        work, filter naics_code "541511" (custom computer programming; 541512 is systems
        design/integration) and work from the winning companies instead.
      - agency: abbreviation (DHS, VA, HHS), sub-agency acronym (USCIS, FEMA, CMS, IRS),
        or a name fragment of 4+ characters ("Homeland", "Veterans"). The response lists
        matched_agencies so you can confirm how it was interpreted.
      - naics_code: 2-6 digits, matched as a prefix. "54151" covers all computer services
        (541511 programming, 541512 systems design/integration, 541519 other); agencies
        code similar work differently (VA files much of its development under 541512).
      - state (place of performance, 2-letter), min_amount (USD obligated).

      Capture filters (from USAspending bulk data): set_aside takes a set-aside code (SBA
      total small business, 8A / 8AN 8(a), HZC HUBZone, SDVOSBC service-disabled veteran,
      WOSB women-owned, NONE no set-aside) or small_business for any small-business code.
      max_offers keeps awards that got at most that many offers (1 means a sole bidder).
      vehicle matches the parent IDV PIID as a prefix, the contract vehicle an order sits
      under (e.g. 47QTCA, a GSA vehicle prefix). In results, null means not reported, not
      none: set-aside is often blank and offers_received is missing on many orders. On task
      orders the set-aside is often recorded on the parent vehicle, not the order, so a
      set_aside filter can miss orders; try vehicle instead. incumbent_small_business is the
      contracting officer's size call for the winner.
      work_type is "services" or "products" (from the PSC code; every award has one). Use
      services to skip brand-name software and hardware resale. Single-offer awards are about
      as common for services (31%) as for products (32%), so one offer on a services award
      does suggest thin competition.

      Dates: signed_date is when the award was signed; end_date is the current period of
      performance end; potential_end_date is the end if all options are exercised. Only
      prime contracts with activity in about the last 2 years are stored. Department of
      Defense data lags ~90 days. Returns at most `limit` awards (default 25, max 50, to keep
      responses within client size limits) plus total_count, each with a usaspending.gov URL.
      When total_count exceeds what was returned, pass next_offset as offset to get the
      next page (or narrow the filters).
      For "who won lately at an agency" prefer recent_awards; for contracts ending soon use
      expiring_contracts.
    TEXT
    input_schema(
      type: "object",
      properties: {
        keyword: { type: "string", maxLength: 200, description: "A contract number (PIID) to look up, or a substring to match in the award description" },
        agency: { type: "string", maxLength: 100, description: "Agency abbreviation, sub-agency acronym, or name fragment" },
        naics_code: { type: "string", description: "NAICS code or prefix (2-6 digits), e.g. 541511 or 54151", pattern: "^[0-9]{2,6}$" },
        state: { type: "string", description: "2-letter place-of-performance state code, e.g. VA", pattern: "^[A-Za-z]{2}$" },
        min_amount: { type: "number", minimum: 0, description: "Minimum award amount in USD" },
        set_aside: { type: "string", pattern: "^[A-Za-z0-9_]{1,20}$",
                     description: "Set-aside code (SBA, 8A, 8AN, HZC, SDVOSBC, WOSB, NONE, ...) or small_business for any small-business set-aside" },
        max_offers: { type: "integer", minimum: 1, maximum: 1000, description: "At most this many offers received (awards with no reported count are excluded)" },
        vehicle: { type: "string", pattern: "^[A-Za-z0-9-]{2,50}$", description: "Parent IDV PIID or prefix, e.g. 47QTCA (the vehicle an order sits under)" },
        work_type: { type: "string", enum: %w[services products], description: "services (PSC starts with a letter) or products (PSC starts with a digit)" },
        days: { type: "integer", minimum: 1, maximum: 3650, description: "Look back this many days by signed date (default 90)" },
        limit: { type: "integer", minimum: 1, maximum: 50, description: "Max awards to return (default 25)" },
        offset: { type: "integer", minimum: 0, maximum: 10_000, description: "Skip this many awards (paging; use next_offset from the previous response)" }
      },
      additionalProperties: false
    )
    annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

    def self.call(keyword: nil, agency: nil, naics_code: nil, state: nil, min_amount: nil, set_aside: nil, max_offers: nil,
                  vehicle: nil, work_type: nil, days: nil, limit: nil, offset: nil, server_context: nil)
      result = AwardSearch.new(keyword:, agency:, naics_code:, state:, min_amount:, set_aside:, max_offers:, vehicle:, work_type:,
                               days:, limit:, offset:).call

      return unmatched_agency(agency) if agency.present? && result.matched_agencies.empty?

      awards = result.awards.map { |a| award_json(a) }
      start = offset.to_i
      next_offset = start + awards.size if start + awards.size < result.total_count
      summary = "#{result.total_count} awards matched#{' by contract number' if result.piid_lookup}; " \
                "showing #{awards.size}#{" from offset #{start}" if start.positive?}" \
                "#{", more with offset #{next_offset}" if next_offset}#{agency_note(result)}" \
                "#{", top: #{awards.first[:recipient][:name]} #{money(awards.first[:amount])}" if awards.any?}."
      if result.piid_lookup && result.total_count > 1
        summary += " This PIID exists under #{result.total_count} awards with different parent vehicles; " \
                   "compare parent_idv_piid, recipient and agency before choosing one."
      end
      respond(summary, { total_count: result.total_count, returned: awards.size, offset: start, next_offset:,
                         matched_by: result.piid_lookup ? "piid" : "description",
                         matched_agencies: result.matched_agencies, awards: })
    end
  end
end
