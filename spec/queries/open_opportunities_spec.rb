require "rails_helper"

RSpec.describe OpenOpportunities do
  let(:today) { Date.new(2026, 11, 29) }
  let!(:va) { create(:agency, toptier_code: "036", abbreviation: "VA", name: "Department of Veterans Affairs") }

  # An award in VA / given NAICS whose last end date lands inside the 18-month window.
  def incumbent(naics: "541512", desc: "IT support services", amount: 1_000_000, ends: today + 200)
    create(:award, awarding_agency: va, naics_code: naics, description: desc, amount:, end_date: ends)
  end

  def run(**args)
    described_class.new(today:, **args).call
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

    it "reports an unmatched agency" do
      expect(described_class.new(agency: "NOPE").unmatched_agency?).to be(true)
    end
  end

  describe "incumbent candidates" do
    it "names a sole incumbent in a small agency+NAICS pool" do
      inc = incumbent(desc: "Zzz unrelated widget maintenance")
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Totally different title")

      item = run(agency: "VA", naics_code: "541512").items.find { |i| i.opportunity == opp }
      expect(item.candidates.map(&:award)).to eq([ inc ])
      expect(item.candidates.first.confidence).to eq("sole_incumbent")
    end

    it "ranks a large pool by title similarity and flags strong matches" do
      create_list(:award, 6, awarding_agency: va, naics_code: "541512", description: "generic services", end_date: today + 150)
      match = incumbent(desc: "Clinical monitoring and intervention software platform", ends: today + 150)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512",
                   title: "Clinical Monitoring and Intervention Software Solution")

      item = run(agency: "VA", naics_code: "541512").items.find { |i| i.opportunity == opp }
      expect(item.candidates.first.award).to eq(match)
      expect(item.candidates.first.confidence).to eq("strong_title_match")
    end

    it "returns no candidate when a large pool has no title match" do
      create_list(:award, 7, awarding_agency: va, naics_code: "541512", description: "database administration", end_date: today + 150)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Quantum telescope fabrication services")

      item = run(agency: "VA", naics_code: "541512").items.find { |i| i.opportunity == opp }
      expect(item.candidates).to be_empty
    end

    it "ignores awards ending outside the 18-month window" do
      incumbent(ends: today + 900)
      opp = create(:opportunity, agency_cgac: "036", naics_code: "541512")

      item = run(agency: "VA", naics_code: "541512").items.find { |i| i.opportunity == opp }
      expect(item.candidates).to be_empty
    end
  end
end
