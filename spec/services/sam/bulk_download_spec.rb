require "rails_helper"

RSpec.describe Sam::BulkDownload do
  let(:url) { described_class::CSV_URL }
  let(:csv_bytes) { file_fixture("sam/opportunities_sample.csv").binread }

  def stub_csv(body)
    stub_request(:get, url).to_return(status: 200, body:)
  end

  it "yields only rows whose NAICS is in the requested set" do
    stub_csv(csv_bytes)
    rows = described_class.new(logger: Logger.new(IO::NULL))
                         .each_opportunity(naics_codes: %w[541519 518210]).to_a
    expect(rows.map { |r| r["NoticeId"] }).to contain_exactly("n-it-1", "n-it-2")
  end

  it "excludes rows outside the NAICS set" do
    stub_csv(csv_bytes)
    rows = described_class.new(logger: Logger.new(IO::NULL))
                         .each_opportunity(naics_codes: %w[541519]).to_a
    expect(rows.map { |r| r["NoticeId"] }).to eq([ "n-it-1" ])
  end

  it "transcodes from cp1252 and keeps embedded commas intact" do
    stub_csv(csv_bytes)
    row = described_class.new(logger: Logger.new(IO::NULL))
                        .each_opportunity(naics_codes: %w[541519]).first
    expect(row["Department/Ind.Agency"]).to eq("VETERANS AFFAIRS, DEPARTMENT OF")
    expect(row["ResponseDeadLine"]).to eq("2026-12-02T11:00:00-05:00")
  end

  it "raises LayoutChanged when the header does not match the pinned columns" do
    stub_csv("NoticeId,Title,Sol#\nn1,x,y\n")
    expect do
      described_class.new(logger: Logger.new(IO::NULL)).each_opportunity(naics_codes: %w[541519]).to_a
    end.to raise_error(described_class::LayoutChanged, /header changed/)
  end

  it "wraps connection failures in Error" do
    stub_request(:get, url).to_raise(Faraday::ConnectionFailed.new("boom"))
    expect do
      described_class.new(logger: Logger.new(IO::NULL)).each_opportunity(naics_codes: %w[541519]).to_a
    end.to raise_error(described_class::Error, /SAM bulk download failed/)
  end
end
