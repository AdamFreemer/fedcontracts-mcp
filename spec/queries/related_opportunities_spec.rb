require "rails_helper"

RSpec.describe RelatedOpportunities do
  let(:agency) { create(:agency, toptier_code: "036", abbreviation: "VA") }
  let(:award) do
    create(:award, awarding_agency: agency, naics_code: "541512",
           description: "Clinical monitoring and intervention software")
  end

  it "returns title matches as Related, best first, with a score and confidence band" do
    match = create(:opportunity, agency_cgac: "036", naics_code: "541512",
                   title: "Clinical Monitoring and Intervention Software Solution")

    result = described_class.for(award)
    expect(result.map(&:opportunity)).to eq([ match ])
    top = result.first
    expect(top.similarity).to be > 0.35
    expect(top.confidence).to eq("close_title_match")
  end

  it "drops notices below the similarity floor instead of attaching weak links" do
    create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Janitorial and groundskeeping services")
    expect(described_class.for(award)).to be_empty
  end

  it "leaves out notices whose response deadline has passed" do
    create(:opportunity, agency_cgac: "036", naics_code: "541512", response_deadline: 2.days.ago,
           title: "Clinical Monitoring and Intervention Software Solution")
    expect(described_class.for(award)).to be_empty
  end

  it "collapses a notice reposted under several ids into one row" do
    3.times { create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Clinical Monitoring and Intervention Software Solution") }
    expect(described_class.for(award).size).to eq(1)
  end

  it "excludes other agencies, other NAICS, inactive, award notices, and the GSA MAS vehicle" do
    create(:opportunity, agency_cgac: "070", naics_code: "541512", title: "Clinical monitoring software") # other agency
    create(:opportunity, agency_cgac: "036", naics_code: "518210", title: "Clinical monitoring software") # other NAICS
    create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Clinical monitoring software", active: false)
    create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Clinical monitoring software",
           base_type: "Award Notice", notice_type: "Award Notice")
    create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Clinical monitoring software",
           solicitation_number: "47QSMD20R0001")

    expect(described_class.for(award)).to be_empty
  end

  it "returns nothing when the award has no NAICS" do
    create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Clinical Monitoring and Intervention Software")
    award.update!(naics_code: nil)
    expect(described_class.for(award)).to be_empty
  end
end
