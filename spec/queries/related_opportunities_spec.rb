require "rails_helper"

RSpec.describe RelatedOpportunities do
  let(:agency) { create(:agency, toptier_code: "036", abbreviation: "VA") }
  let(:award) do
    create(:award, awarding_agency: agency, naics_code: "541512",
           description: "Clinical monitoring and intervention software")
  end

  it "finds active forward-looking notices in the same agency and NAICS, best title match first" do
    match = create(:opportunity, agency_cgac: "036", naics_code: "541512",
                   title: "Clinical Monitoring and Intervention Software Solution")
    _weak = create(:opportunity, agency_cgac: "036", naics_code: "541512", title: "Janitorial services")

    expect(described_class.for(award).first).to eq(match)
  end

  it "excludes other agencies, other NAICS, inactive, award notices, and the GSA MAS vehicle" do
    create(:opportunity, agency_cgac: "070", naics_code: "541512")                 # other agency
    create(:opportunity, agency_cgac: "036", naics_code: "518210")                 # other NAICS
    create(:opportunity, agency_cgac: "036", naics_code: "541512", active: false)  # inactive
    create(:opportunity, agency_cgac: "036", naics_code: "541512", base_type: "Award Notice", notice_type: "Award Notice")
    create(:opportunity, agency_cgac: "036", naics_code: "541512", solicitation_number: "47QSMD20R0001")

    expect(described_class.for(award)).to be_empty
  end

  it "returns nothing when the award has no NAICS" do
    create(:opportunity, agency_cgac: "036", naics_code: "541512")
    award.update!(naics_code: nil)
    expect(described_class.for(award)).to be_empty
  end
end
