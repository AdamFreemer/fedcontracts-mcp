require "rails_helper"

RSpec.describe CaptureFilter do
  let!(:sba) { create(:award, set_aside_code: "SBA", offers_received: 4, parent_idv_piid: "NNG15SD32B") }
  let!(:sdvosb) { create(:award, set_aside_code: "SDVOSBC", offers_received: 1, parent_idv_piid: "47QTCA22D0057") }
  let!(:open_award) { create(:award, set_aside_code: "NONE", offers_received: 2) }
  let!(:unknown) { create(:award) }

  def apply(**args) = described_class.new(**args).apply(Award.all)

  it "leaves the scope alone with no inputs" do
    expect(apply).to contain_exactly(sba, sdvosb, open_award, unknown)
  end

  it "matches a raw code case-insensitively, or every small-business code" do
    expect(apply(set_aside: " sba ")).to contain_exactly(sba)
    expect(apply(set_aside: "Small_Business")).to contain_exactly(sba, sdvosb)
    expect(described_class::SMALL_BUSINESS_SET_ASIDES).not_to include("NONE")
  end

  it "applies max_offers (clamped to at least 1), excluding unreported counts" do
    expect(apply(max_offers: 2)).to contain_exactly(sdvosb, open_award)
    expect(apply(max_offers: 0)).to contain_exactly(sdvosb)
  end

  it "matches vehicle as a parent IDV prefix with LIKE wildcards literal" do
    expect(apply(vehicle: "nng15")).to contain_exactly(sba)
    expect(apply(vehicle: "_")).to be_empty
  end

  it "splits services from products by PSC code" do
    sba.update!(psc_code: "DA01")
    sdvosb.update!(psc_code: "7030")
    open_award.update!(psc_code: nil)
    expect(apply(work_type: "services")).to contain_exactly(sba)
    expect(apply(work_type: "Products")).to contain_exactly(sdvosb)
    expect(apply(work_type: "other")).to contain_exactly(sba, sdvosb, open_award, unknown)
  end

  it "combines filters with AND" do
    expect(apply(set_aside: "small_business", max_offers: 1, vehicle: "47QTCA")).to contain_exactly(sdvosb)
  end
end
