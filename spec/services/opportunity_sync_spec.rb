require "rails_helper"

RSpec.describe OpportunitySync do
  let(:logger) { Logger.new(IO::NULL) }

  # Yields canned CSV-shaped rows (string keys, as Sam::BulkDownload does).
  class FakeOppDownloader
    def initialize(rows) = @rows = rows
    def each_opportunity(naics_codes:, &block)
      return enum_for(:each_opportunity, naics_codes:) unless block

      @rows.each(&block)
    end
  end

  def row(id, naics: "541519", **over)
    { "NoticeId" => id, "Title" => "Title #{id}", "Sol#" => " 36C10B26Q0737 ", "Type" => "Sources Sought",
      "BaseType" => "Sources Sought", "CGAC" => "036", "Department/Ind.Agency" => "VETERANS AFFAIRS, DEPARTMENT OF",
      "Sub-Tier" => "VA", "PostedDate" => "2026-11-20 10:00:00", "ResponseDeadLine" => "2026-12-02T11:00:00-05:00",
      "NaicsCode" => naics, "SetASideCode" => "SBA", "SetASide" => "Total Small Business", "Active" => "Yes",
      "ArchiveDate" => "2026-12-20", "AwardNumber" => "", "Link" => "https://sam.gov/opp/#{id}/view",
      "Description" => "big body" }.merge(over.transform_keys(&:to_s))
  end

  def sync(rows)
    described_class.new(downloader: FakeOppDownloader.new(rows), naics_codes: %w[541519 518210], logger:).call
  end

  it "upserts opportunities and records a succeeded run" do
    result = sync([ row("n1"), row("n2", naics: "518210") ])

    expect(Opportunity.count).to eq(2)
    expect(result.seen).to eq(2)
    expect(result.upserted).to eq(2)
    expect(result.sync_run).to have_attributes(kind: "opportunities", status: "succeeded")
    expect(result.sync_run.details).to include("seen" => 2, "upserted" => 2)
  end

  it "maps fields, strips the solicitation number, and keeps Description out of raw" do
    sync([ row("n1") ])
    opp = Opportunity.find_by(notice_id: "n1")

    expect(opp).to have_attributes(
      solicitation_number: "36C10B26Q0737", notice_type: "Sources Sought", agency_cgac: "036",
      naics_code: "541519", set_aside_code: "SBA", active: true,
      ui_link: "https://sam.gov/opp/n1/view", archive_date: Date.new(2026, 12, 20)
    )
    expect(opp.response_deadline).to eq(Time.zone.parse("2026-12-02T11:00:00-05:00"))
    expect(opp.raw).not_to have_key("Description")
    expect(opp.raw).to include("NoticeId" => "n1")
  end

  it "files Navy, Army and Air Force notices under DoD (097), keeping the original code in raw" do
    sync([ row("navy", "CGAC" => "017"), row("army", "CGAC" => "021"), row("af", "CGAC" => "057"), row("dod", "CGAC" => "097") ])

    expect(Opportunity.pluck(:agency_cgac).uniq).to eq([ "097" ])
    expect(Opportunity.find_by(notice_id: "navy").raw["CGAC"]).to eq("017")
  end

  it "is idempotent: a second run updates in place, not duplicates" do
    sync([ row("n1", "Title" => "First") ])
    sync([ row("n1", "Title" => "Second") ])

    expect(Opportunity.count).to eq(1)
    expect(Opportunity.first.title).to eq("Second")
  end

  it "keeps the last row when a batch repeats a notice_id" do
    sync([ row("dup", "Title" => "A"), row("dup", "Title" => "B") ])

    expect(Opportunity.count).to eq(1)
    expect(Opportunity.first.title).to eq("B")
  end

  it "marks the run failed and re-raises when the download errors" do
    downloader = FakeOppDownloader.new([])
    allow(downloader).to receive(:each_opportunity).and_raise(Sam::BulkDownload::LayoutChanged, "header changed")

    expect { described_class.new(downloader:, logger:).call }.to raise_error(Sam::BulkDownload::LayoutChanged)
    expect(SyncRun.opportunities.last).to have_attributes(status: "failed", error: /header changed/)
  end
end
