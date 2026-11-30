module Tools
  # Shared response helpers. Each tool stays a thin layer over a query object.
  class Base < MCP::Tool
    class << self
      private

      # Structured content for clients that read it, plus a text summary and the same
      # JSON as text for clients that only read content blocks.
      def respond(summary, data)
        payload = data.merge(data_freshness: data_freshness)
        MCP::Tool::Response.new(
          [ { type: "text", text: summary }, { type: "text", text: JSON.generate(payload) } ],
          structured_content: payload
        )
      end

      def unmatched_agency(agency)
        error("No agency matched #{agency.inspect}. Try an abbreviation (DHS, VA), a sub-agency acronym (USCIS), or part of the name.")
      end

      def agency_note(result)
        result.matched_agencies.any? ? " (agency: #{result.matched_agencies.join(', ')})" : ""
      end

      def error(message)
        MCP::Tool::Response.new([ { type: "text", text: message } ], error: true)
      end

      def data_freshness
        DataHealth.new.freshness
      end

      def award_json(award)
        {
          piid: award.piid,
          recipient: { name: award.recipient.name, uei: award.recipient.uei },
          agency: award.awarding_agency.name,
          agency_abbreviation: award.awarding_agency.abbreviation,
          sub_agency: award.awarding_sub_agency,
          amount: award.amount&.to_f,
          description: award.description,
          signed_date: award.action_date&.iso8601,
          start_date: award.start_date&.iso8601,
          end_date: award.end_date&.iso8601,
          potential_end_date: award.potential_end_date&.iso8601,
          current_period_ended: award.end_date.present? && award.end_date < Date.current,
          naics_code: award.naics_code,
          psc_code: award.psc_code,
          place_of_performance_state: award.place_of_performance_state,
          set_aside_code: award.set_aside_code,
          set_aside: award.set_aside,
          offers_received: award.offers_received,
          extent_competed_code: award.extent_competed_code,
          extent_competed: award.extent_competed,
          parent_idv_piid: award.parent_idv_piid,
          pricing_type: award.pricing_type,
          awarding_office: award.awarding_office,
          incumbent_small_business: award.incumbent_small_business,
          solicitation_number: award.solicitation_number,
          url: award.usaspending_url
        }
      end

      def opportunity_json(opp)
        {
          notice_id: opp.notice_id,
          solicitation_number: opp.solicitation_number,
          title: opp.title,
          notice_type: opp.notice_type,
          base_type: opp.base_type,
          agency: opp.agency_name,
          sub_tier: opp.sub_tier,
          naics_code: opp.naics_code,
          set_aside_code: opp.set_aside_code,
          set_aside: opp.set_aside,
          posted_date: opp.posted_at&.iso8601,
          response_deadline: opp.response_deadline&.iso8601,
          active: opp.active,
          description: opp.description,
          sam_url: opp.ui_link
        }
      end

      # Compact view of a related open opportunity for embedding in an award's
      # response. Takes a RelatedOpportunities::Related (notice + score + band).
      def related_opportunity_json(related)
        opp = related.opportunity
        {
          notice_id: opp.notice_id,
          solicitation_number: opp.solicitation_number,
          title: opp.title,
          notice_type: opp.notice_type,
          response_deadline: opp.response_deadline&.iso8601,
          title_similarity: related.similarity,
          confidence: related.confidence,
          sam_url: opp.ui_link
        }
      end

      # Compact incumbent-candidate view: a confidence, a reason, and the facts and
      # links a client needs to confirm which (if any) is the real predecessor.
      def candidate_json(candidate)
        award = candidate.award
        {
          confidence: candidate.confidence,
          title_similarity: candidate.similarity,
          reason: candidate.reason,
          incumbent: { name: award.recipient.name, uei: award.recipient.uei },
          amount: award.amount&.to_f,
          piid: award.piid,
          parent_idv_piid: award.parent_idv_piid,
          naics_code: award.naics_code,
          end_date: ([ award.end_date, award.potential_end_date ].compact.max)&.iso8601,
          description: award.description,
          url: award.usaspending_url
        }
      end

      def money(amount)
        "$#{ActiveSupport::NumberHelper.number_to_delimited(amount.to_f.round)}"
      end
    end
  end
end
