require "rails_helper"

RSpec.describe OpenOpportunities do
  let(:today) { Date.new(2026, 11, 29) }
  let(:now) { today.in_time_zone.change(hour: 12) }
  let!(:va) { create(:agency, toptier_code: "036", abbreviation: "VA", name: "Department of Veterans Affairs") }

  # An award in VA / given NAICS whose last end date lands inside the 18-month window.
  def incumbent(naics: "541512", desc: "IT support services", amount: 1_000_000, ends: today + 200, **attrs)
    create(:award, awarding_agency: va, naics_code: naics, description: desc, amount:, end_date: ends, **attrs)
  end

  def run(**args)
    described_class.new(today:, now:, **args).call
  end

  def item_for(opp, **args)
    run(agency: "VA", naics_code: "541512", **args).items.find { |i| i.opportunity.id == opp.id }
  end

  describe "filtering" do
    it "returns active opportunities in the NAICS and department" do
      create(:opportunity, agency_cgac: "036", naics_code: "541512")
      create(:opportunity, agency_cgac: "070", naics_code: "541512") # DHS
      create(:opportunity, agency_cgac: "036", naics_code: "518210") # other NAICS
      create(:opportunity, agency_cgac: "036", naics_code: "541512", active: false)

      result = run(agency: "VA", naics_code: "541512")
      expect(result.total_count).to eq(1)
      expect(result.matched_agencies).to eq([ "Department of Veterans Affairs" ])
    end

    it "excludes the GSA Multiple Award Schedule vehicle" do
      create(:opportunity, solicitation_number: "47QSMD20R0001", agency_cgac: "047", naics_code: "541512")
      expect(run(naics_code: "541512").total_count).to eq(0)
    end

    it "defaults to forward-looking notice types and can be narrowed" do
      create(:opportunity, base_type: "Sources Sought", notice_type: "Sources Sought")
      create(:opportunity, base_type: "Award Notice", notice_type: "Award Notice")
      create(:opportunity, base_type: "Solicitation", notice_type: "Solicitation")

      expect(run.total_count).to eq(2) # award notice excluded by default
      expect(run(notice_type: "sources_sought").total_count).to eq(1)
    end

    it "filters by set-aside, with a small-business group" do
      create(:opportunity, set_aside_code: "SDVOSBC")
      create(:opportunity, set_aside_code: "8A")
      create(:opportunity, set_aside_code: nil)

      expect(run(set_aside: "8A").total_count).to eq(1)
      expect(run(set_aside: "small_business").total_count).to eq(2)
    end

    it "filters by response deadline window" do
      create(:opportunity, response_deadline: today + 5)
      create(:opportunity, response_deadline: today + 90)
      create(:opportunity, response_deadline: nil)

      expect(run(due_within_days: 30).total_count).to eq(1)
    end

    it "finds notices by keyword in the title or text, requiring every word" do
      create(:opportunity, title: "SNOMED CT and Related Services")
      create(:opportunity, title: "Terminology licensing", description: "National membership in SNOMED International.")
      create(:opportunity, title: "Enterprise Service Desk")

      expect(run(keyword: "snomed").total_count).to eq(2)
      expect(run(keyword: "snomed international").total_count).to eq(1)
      expect(run(keyword: "service desk").items.map { |i| i.opportunity.title }).to eq([ "Enterprise Service Desk" ])
    end

    it "finds a notice by solicitation number" do
      create(:opportunity, title: "Remediation support", solicitation_number: "36C10B27Q0144")
      create(:opportunity, title: "Other notice", solicitation_number: "36C10B27Q0999")
      expect(run(keyword: "36C10B27Q0144").items.map { |i| i.opportunity.title }).to eq([ "Remediation support" ])
    end

    it "treats keyword wildcards literally" do
      create(:opportunity, title: "100% remote help desk")
      create(:opportunity, title: "Help desk")
      expect(run(keyword: "100%").total_count).to eq(1)
    end

    it "reports an unmatched agency" do
      expect(described_class.new(agency: "NOPE").unmatched_agency?).to be(true)
    end
  end

  describe "sub-agency resolution" do
    let!(:dhs) { create(:agency, toptier_code: "070", abbreviation: "DHS", name: "Department of Homeland Security") }

    before do
      create(:award, awarding_agency: dhs, awarding_sub_agency: "U.S. Citizenship and Immigration Services")
      create(:opportunity, agency_cgac: "070", sub_tier: "US CITIZENSHIP AND IMMIGRATION SERVICES", title: "USCIS cloud")
      create(:opportunity, agency_cgac: "070", sub_tier: "FEDERAL EMERGENCY MANAGEMENT AGENCY", title: "FEMA grants system")
    end

    it "resolves a sub-agency to its department and narrows on SAM's sub-tier" do
      query = described_class.new(agency: "USCIS", today:, now:)
      expect(query.unmatched_agency?).to be(false)

      result = query.call
      expect(result.items.map { |i| i.opportunity.title }).to eq([ "USCIS cloud" ])
      expect(result.sub_agency_scope).to be(true)
    end

    it "matches SAM's abbreviated sub-tier spelling (DEPT OF THE NAVY)" do
      dod = create(:agency, toptier_code: "097", abbreviation: "DOD", name: "Department of Defense")
      create(:award, awarding_agency: dod, awarding_sub_agency: "Department of the Navy")
      create(:opportunity, agency_cgac: "097", sub_tier: "DEPT OF THE NAVY", title: "NILE engineering")
      create(:opportunity, agency_cgac: "097", sub_tier: "DEPT OF THE ARMY", title: "Army logistics")

      result = described_class.new(agency: "Navy", today:, now:).call
      expect(result.items.map { |i| i.opportunity.title }).to eq([ "NILE engineering" ])
    end

    it "matches the whole department for a department abbreviation" do
      result = described_class.new(agency: "DHS", today:, now:).call
      expect(result.total_count).to eq(2)
      expect(result.sub_agency_scope).to be(false)
    end
  end

  describe "procurement grouping and status" do
    it "collapses reposts of one procurement into its newest notice with a count" do
      old = create(:opportunity, title: "Enterprise Service Desk", posted_at: 20.days.ago)
      create(:opportunity, title: "ENTERPRISE SERVICE DESK", posted_at: 10.days.ago)
      newest = create(:opportunity, title: "Enterprise Service Desk", posted_at: 1.day.ago)

      result = run
      expect(result.total_count).to eq(1)
      item = result.items.first
      expect(item.opportunity.id).to eq(newest.id)
      expect(item.opportunity.id).not_to eq(old.id)
      expect(item.notice_count).to eq(3)
    end

    it "keeps same-title notices from different sub-tiers apart" do
      create(:opportunity, title: "IT Support", sub_tier: "VETERANS HEALTH ADMINISTRATION")
      create(:opportunity, title: "IT Support", sub_tier: "VETERANS BENEFITS ADMINISTRATION")
      expect(run.total_count).to eq(2)
    end

    it "hides notices whose response deadline has passed unless asked, and labels status" do
      create(:opportunity, title: "Closed one", response_deadline: today - 3)
      create(:opportunity, title: "Open one", response_deadline: today + 3)
      create(:opportunity, title: "No deadline", response_deadline: nil)

      expect(run.items.map { |i| [ i.opportunity.title, i.status ] })
        .to contain_exactly([ "Open one", "open" ], [ "No deadline", "no_deadline" ])
      expect(run(include_closed: true).items.map(&:status)).to include("response_closed")
    end

    it "flags notices whose text signals a sole-source or superseded procurement" do
      create(:opportunity, title: "ILEAD 2.0", description: "VA intends to award a sole source contract to Cognitive Medical Systems.")
      create(:opportunity, title: "Old RFI", description: "This RFI has been superseded by RFI 36C10X.")
      flags = run.items.to_h { |i| [ i.opportunity.title, i.text_flags ] }

      expect(flags["ILEAD 2.0"]).to eq([ "sole_source_intent" ])
      expect(flags["Old RFI"]).to eq([ "superseded_or_cancelled" ])
    end
  end

  describe "incumbent candidates" do
    it "labels a lone pool candidate by its (missing) evidence, not by scarcity" do
      inc = incumbent(desc: "Zzz unrelated widget maintenance")
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Totally different title")

      item = item_for(opp)
      expect(item.candidates.map(&:award)).to eq([ inc ])
      expect(item.candidates.first.confidence).to eq("agency_naics_only")
      expect(item.candidate_pool_size).to eq(1)
    end

    it "ranks a large pool by title similarity and labels a close match" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "generic services", end_date: today + 150)
      match = incumbent(desc: "Clinical monitoring and intervention software platform", ends: today + 150)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512",
                   title: "Clinical Monitoring and Intervention Software Solution")

      item = item_for(opp)
      expect(item.candidates.first.award).to eq(match)
      expect(item.candidates.first.confidence).to eq("close_title_match")
      expect(item.candidate_pool_size).to eq(7)
    end

    it "puts a contractor named in the notice text first, even without a title match" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "generic services", end_date: today + 150)
      named = incumbent(desc: "Portfolio support", recipient: create(:recipient, name: "GOVCIO, LLC"))
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Health Services Portfolio",
                   description: "The incumbent contractor is GovCIO under the current task order.")

      top = item_for(opp).candidates.first
      expect(top.award).to eq(named)
      expect(top.confidence).to eq("named_in_notice")
    end

    it "drops weak matches when the notice names its awardee" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "network support services", end_date: today + 150) # 0.33: weak band
      named = incumbent(desc: "Licensing", recipient: create(:recipient, name: "SNOMED INTERNATIONAL LTD"))
      plain = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Terminology services and related support")
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Terminology services and related support 2",
                   description: "Membership will be provided by SNOMED International under this award.")

      # Without a named awardee, the same pool yields weak title matches...
      expect(item_for(plain).candidates.map(&:confidence)).to include("weak_title_match")
      # ...but beside the named awardee they are dropped.
      expect(item_for(opp).candidates.map(&:award)).to eq([ named ])
    end

    it "drops weak matches on a sole-source notice even when the awardee isn't in the data" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "learning management services", end_date: today + 150)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Learning management services platform",
                   description: "VA intends to award a sole source contract to Cognitive Medical Systems.")

      item = item_for(opp)
      expect(item.text_flags).to include("sole_source_intent")
      expect(item.candidates.map(&:confidence)).to all(eq("close_title_match"))
    end

    it "matches a contractor name only as whole words" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "generic services", end_date: today + 150)
      incumbent(desc: "Fraud analytics", recipient: create(:recipient, name: "ANALYTICA LLC"))
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Anti-fraud proof of concept",
                   description: "Vendors will apply analytical methods and machine learning.")

      expect(item_for(opp).candidates.map(&:confidence)).not_to include("named_in_notice")
    end

    it "treats a PIID cited in the notice as the strongest evidence" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "generic services", end_date: today + 150)
      cited = incumbent(desc: "Help desk", piid: "36C10B22N10070023")
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Service desk recompete",
                   description: "This follow-on replaces contract 36C10B22-N-10070023.")

      top = item_for(opp).candidates.first
      expect(top.award).to eq(cited)
      expect(top.confidence).to eq("piid_in_notice")
      expect(top.reason).to include("36C10B22N10070023", "Unverified")
    end

    it "returns no candidate when a large pool has no evidence" do
      create_list(:award, 7, awarding_agency: va, naics_code: "541512", description: "database administration", end_date: today + 150)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Quantum telescope fabrication services")

      expect(item_for(opp).candidates).to be_empty
    end

    it "ignores awards ending outside the 18-month window" do
      incumbent(ends: today + 900)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512")

      expect(item_for(opp).candidates).to be_empty
    end
  end
end
