# Streams SAM.gov's active Contract Opportunities, keeps the rows in our NAICS set,
# and upserts them into opportunities. Records each run in sync_runs (kind
# "opportunities"), separate from the award pipeline: if this fails, award data and
# its freshness are unaffected.
class OpportunitySync
  BATCH_SIZE = 1_000
  # Full-text Description is stored truncated in its own column (it names the
  # incumbent often enough to disambiguate candidates); keep it out of raw so rows
  # stay small.
  RAW_SKIP = %w[Description].freeze
  DESCRIPTION_LIMIT = 2_000
  # SAM codes the military departments under their own CGAC, while USAspending files
  # their awards under the Department of Defense (097). Fold them into 097 so agency
  # filters and incumbent matching see them; the original code stays in raw["CGAC"].
  CGAC_PARENTS = { "017" => "097", "021" => "097", "057" => "097" }.freeze # Navy, Army, Air Force

  Result = Data.define(:sync_run, :seen, :upserted)

  def initialize(downloader: Sam::BulkDownload.new, naics_codes: AwardSync.naics_codes, logger: Rails.logger)
    @downloader = downloader
    @naics_codes = naics_codes
    @logger = logger
  end

  def call
    sync_run = SyncRun.create!(kind: "opportunities", started_at: Time.current)
    seen = upserted = 0

    @downloader.each_opportunity(naics_codes: @naics_codes).each_slice(BATCH_SIZE) do |rows|
      mapped = rows.map { |row| map(row) }.index_by { |r| r[:notice_id] }.values
      seen += rows.size
      upserted += upsert(mapped)
    end

    details = { seen:, upserted:, naics: @naics_codes }
    sync_run.update!(status: :succeeded, finished_at: Time.current, records_upserted: upserted, details:)
    @logger.info("[OpportunitySync] done: #{details}")
    Result.new(sync_run:, seen:, upserted:)
  rescue StandardError => e
    sync_run&.update!(status: :failed, finished_at: Time.current, records_upserted: upserted.to_i,
                      error: "#{e.class}: #{e.message}".truncate(1000))
    raise
  end

  private

  def upsert(rows)
    return 0 if rows.empty?

    Opportunity.upsert_all(rows, unique_by: :notice_id)
    rows.size
  end

  def map(row)
    {
      notice_id: row["NoticeId"].to_s.strip,
      solicitation_number: row["Sol#"].to_s.strip.presence,
      title: row["Title"].to_s.strip.presence,
      notice_type: row["Type"].to_s.strip.presence,
      base_type: row["BaseType"].to_s.strip.presence,
      posted_at: parse_time(row["PostedDate"]),
      response_deadline: parse_time(row["ResponseDeadLine"]),
      naics_code: row["NaicsCode"].to_s.strip.presence,
      set_aside_code: row["SetASideCode"].to_s.strip.presence,
      set_aside: row["SetASide"].to_s.strip.presence,
      agency_cgac: row["CGAC"].to_s.strip.presence&.then { |c| CGAC_PARENTS.fetch(c, c) },
      agency_name: row["Department/Ind.Agency"].to_s.strip.presence,
      sub_tier: row["Sub-Tier"].to_s.strip.presence,
      award_number: row["AwardNumber"].to_s.strip.presence,
      ui_link: row["Link"].to_s.strip.presence,
      active: parse_bool(row["Active"]),
      archive_date: parse_date(row["ArchiveDate"]),
      description: row["Description"].to_s.strip.presence&.truncate(DESCRIPTION_LIMIT),
      raw: row.to_h.except(*RAW_SKIP)
    }
  end

  def parse_time(value)
    Time.zone.parse(value.to_s.strip) if value.to_s.strip.present?
  rescue ArgumentError
    nil
  end

  def parse_date(value)
    Date.iso8601(value.to_s.strip[0, 10]) if value.to_s.strip.present?
  rescue Date::Error
    nil
  end

  def parse_bool(value)
    value.to_s.strip.casecmp("yes").zero?
  end
end
