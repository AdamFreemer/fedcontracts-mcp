module Tools
  class ExpiringContracts < Base
    tool_name "expiring_contracts"
    title "Contracts ending soon"
    description <<~TEXT
      Federal IT/software contracts with an end date in the next N days (default 180), soonest
      first, with the incumbent company. To look further out, set starting_in_days: the window
      then runs from that many days ahead for within_days days (for "ending next year", start
      at the days until Jan 1 and use within_days 365). When total_count exceeds what was
      returned, pass next_offset as offset for the next page. Upcoming recompetes are hiring signals: incumbents
      staff up to defend, competitors staff up to bid, and the winner often hires the
      incumbent's people.

      Each contract has an option_status:
      - final_period: its last possible end date is in the window. Likely recompete.
      - options_remaining: the current period ends in the window but option years can extend
        it to final_end_date. Likely renewal with the same incumbent, a weaker signal.
      - unknown: option status not loaded yet (rare; the end-date sync has not covered it).
      Set recompete_only=true to return only final_period contracts.
      current_period_ended=true means the recorded current period (end_date) is already past while a later
      potential end date is in the window: the contract was probably extended by a modification not yet
      reported, or it lapsed. Say which dates you are reading from, and treat its status as unconfirmed.

      Coverage: only contracts with activity in about the last 2 years are stored, so a quiet
      contract ending soon can be missing. Contracts that already ended are not listed. DoD
      data lags ~90 days. agency accepts an abbreviation, sub-agency acronym, or 4+ character
      name fragment; use min_amount to skip small orders.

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

      Each contract carries related_opportunities: open SAM.gov notices in the same agency and NAICS that
      may be its follow-on, each with a title_similarity and a confidence (close_title_match / weak_title_match),
      filtered to notices that clear a similarity floor and de-duplicated across reposts. Same fuzzy match as
      open_opportunities, from the contract's side; candidates, not certainties. Empty when nothing qualifies.
    TEXT
    input_schema(
      type: "object",
      properties: {
        agency: { type: "string", maxLength: 100, description: "Agency abbreviation, sub-agency acronym, or name fragment (optional)" },
        within_days: { type: "integer", minimum: 1, maximum: 730, description: "Window length in days (default 180)" },
        starting_in_days: { type: "integer", minimum: 0, maximum: 730, description: "Start the window this many days from today (default 0)" },
        min_amount: { type: "number", minimum: 0, description: "Minimum award amount in USD" },
        recompete_only: { type: "boolean", description: "Only contracts in their final period (default false)" },
        set_aside: { type: "string", pattern: "^[A-Za-z0-9_]{1,20}$",
                     description: "Set-aside code (SBA, 8A, 8AN, HZC, SDVOSBC, WOSB, NONE, ...) or small_business for any small-business set-aside" },
        max_offers: { type: "integer", minimum: 1, maximum: 1000, description: "At most this many offers received (awards with no reported count are excluded)" },
        vehicle: { type: "string", pattern: "^[A-Za-z0-9-]{2,50}$", description: "Parent IDV PIID or prefix, e.g. 47QTCA (the vehicle an order sits under)" },
        work_type: { type: "string", enum: %w[services products], description: "services (PSC starts with a letter) or products (PSC starts with a digit)" },
        limit: { type: "integer", minimum: 1, maximum: 50, description: "Max contracts to return (default 25)" },
        offset: { type: "integer", minimum: 0, maximum: 10_000, description: "Skip this many contracts (paging; use next_offset from the previous response)" }
      },
      additionalProperties: false
    )
    annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

    def self.call(agency: nil, within_days: nil, starting_in_days: nil, min_amount: nil, recompete_only: false, set_aside: nil,
                  max_offers: nil, vehicle: nil, work_type: nil, limit: nil, offset: nil, server_context: nil)
      result = ::ExpiringContracts.new(agency:, within_days:, starting_in_days:, min_amount:, recompete_only:, set_aside:,
                                       max_offers:, vehicle:, work_type:, limit:, offset:).call
      return unmatched_agency(agency) if agency.present? && result.matched_agencies.empty?

      contracts = result.items.map do |item|
        related = RelatedOpportunities.for(item.award).map { |rel| related_opportunity_json(rel) }
        award_json(item.award).merge(option_status: item.status, final_end_date: item.final_end_date&.iso8601,
                                     current_period_ended: item.award.end_date.present? && item.award.end_date < Date.current,
                                     related_opportunities: related)
      end
      counts = contracts.group_by { |c| c[:option_status] }.transform_values(&:size)
      start = offset.to_i
      next_offset = start + contracts.size if start + contracts.size < result.total_count
      summary = "#{result.total_count} contracts ending in the window #{result.window_start}..#{result.window_end}" \
                "#{agency_note(result)}; showing #{contracts.size}#{" from offset #{start}" if start.positive?} " \
                "(#{::ExpiringContracts::STATUSES.map { |s| "#{counts.fetch(s, 0)} #{s}" }.join(', ')})" \
                "#{", more with offset #{next_offset}" if next_offset}."
      if result.unchecked_count.positive?
        summary += " #{result.unchecked_count} contracts in the window have unknown option status (end dates not loaded yet)" \
                   "#{', so recompete_only may be incomplete' if recompete_only}."
      end
      respond(summary, { total_count: result.total_count, returned: contracts.size, offset: start, next_offset:,
                         window_start: result.window_start.iso8601, window_end: result.window_end.iso8601,
                         unchecked_count: result.unchecked_count,
                         matched_agencies: result.matched_agencies, contracts: })
    end
  end
end
