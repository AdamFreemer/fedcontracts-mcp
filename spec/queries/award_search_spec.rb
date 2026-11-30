require "rails_helper"

RSpec.describe AwardSearch do
  let!(:data) { build_query_fixtures }

  def search(**args)
    described_class.new(today: QueryFixtures::TODAY, **args).call
  end

  it "defaults to awards signed in the last 90 days, newest first" do
    result = search
    expect(result.awards).to eq([ data[:doj_small], data[:va_platform], data[:va_cms], data[:didit] ])
    expect(result.total_count).to eq(4)
  end

  it "matches keywords in the description, including punctuation" do
    expect(search(keyword: "DID(IT)").awards).to eq([ data[:didit] ])
    expect(search(keyword: "va.gov").awards).to eq([ data[:va_platform] ])
  end

  it "treats LIKE wildcards in keywords literally" do
    expect(search(keyword: "%").awards).to be_empty
  end

  describe "contract number lookup" do
    let(:piid) { data[:dgib].piid }

    it "returns the award for a PIID keyword even when it was signed outside the days window" do
      expect(search(keyword: piid, days: 1)).to have_attributes(awards: [ data[:dgib] ], piid_lookup: true)
    end

    it "ignores case and punctuation in the PIID" do
      dashed = "#{piid[0, 8].downcase}-#{piid[8..]}"
      expect(search(keyword: dashed).awards).to eq([ data[:dgib] ])
    end

    it "returns every award sharing a PIID under different vehicles" do
      twin = create(:award, piid:, parent_idv_piid: "OTHERVEHICLE1", action_date: QueryFixtures::TODAY - 2000)
      expect(search(keyword: piid).awards).to contain_exactly(data[:dgib], twin)
    end

    it "falls back to description search when no award has that PIID" do
      result = search(keyword: "ZZZZ99999999")
      expect(result).to have_attributes(awards: [], piid_lookup: false)
    end
  end

  it "filters by agency and reports what matched" do
    result = search(agency: "VA")
    expect(result.awards).to contain_exactly(data[:va_platform], data[:va_cms])
    expect(result.matched_agencies).to eq([ "Department of Veterans Affairs" ])
  end

  it "filters by NAICS, state (case-insensitive), and minimum amount" do
    expect(search(naics_code: "541512").awards).to eq([ data[:didit] ])
    expect(search(state: "dc").awards).to eq([ data[:va_platform] ])
    expect(search(min_amount: 10_000_000).awards).to eq([ data[:va_platform], data[:didit] ])
  end

  it "widens the window with days" do
    expect(search(agency: "DHS", days: 365).awards).to eq([ data[:didit], data[:fema_cloud] ])
  end

  it "applies the limit but reports the full count" do
    result = search(limit: 2)
    expect(result.awards.size).to eq(2)
    expect(result.total_count).to eq(4)
  end

  it "matches NAICS as a prefix" do
    expect(search(naics_code: "54151").total_count).to eq(4)
    expect(search(naics_code: "541511").awards).to eq([ data[:va_platform] ])
    expect(search(naics_code: "518", days: 365).awards).to eq([ data[:fema_cloud] ])
    expect(search(naics_code: "5182100").awards).to be_empty
  end

  it "pages with offset in the same order" do
    all = search.awards
    expect(search(limit: 2, offset: 2).awards).to eq(all[2, 2])
    expect(search(offset: 10).awards).to be_empty
    expect(search(offset: 10).total_count).to eq(4)
  end

  it "filters by set-aside code or the small_business group" do
    expect(search(set_aside: "SBA").awards).to eq([ data[:didit] ])
    expect(search(set_aside: "none").awards).to eq([ data[:va_platform] ])
    expect(search(set_aside: "small_business").awards).to eq([ data[:va_cms], data[:didit] ])
  end

  it "filters by max_offers, excluding awards with no reported count" do
    expect(search(max_offers: 1).awards).to eq([ data[:va_platform] ])
    expect(search(max_offers: 3).awards).to eq([ data[:va_platform], data[:didit] ])
  end

  it "filters by vehicle as a case-insensitive parent IDV prefix" do
    expect(search(vehicle: "47qtca").awards).to eq([ data[:didit] ])
    expect(search(vehicle: "47QTCA", days: 365).awards).to eq([ data[:didit], data[:fema_cloud] ])
    expect(search(vehicle: "47%").awards).to be_empty
  end
end
