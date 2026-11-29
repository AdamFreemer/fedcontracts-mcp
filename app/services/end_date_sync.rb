# Fills awards.potential_end_date (the end date if every option is exercised), the
# capture fields below, and recipients.parent_name from USAspending bulk downloads,
# which carry all of them; the search API used by AwardSync has none. Uses the same 30-day windows as
# AwardSync. Any change to a contract's options is a modification, which moves its
# latest action date into the next daily window, so a 7-day daily run keeps this current.
class EndDateSync
  BATCH_SIZE = 1_000
  # Bulk CSV column => awards column, copied as text (empty becomes NULL).
  TEXT_COLUMNS = {
    "type_of_set_aside_code" => :set_aside_code,
    "type_of_set_aside" => :set_aside,
    "extent_competed_code" => :extent_competed_code,
    "extent_competed" => :extent_competed,
    "parent_award_id_piid" => :parent_idv_piid,
    "type_of_contract_pricing" => :pricing_type,
    "awarding_office_name" => :awarding_office,
    "solicitation_identifier" => :solicitation_number
  }.freeze
  BUSINESS_SIZES = { "SMALL BUSINESS" => true, "OTHER THAN SMALL BUSINESS" => false }.freeze
  # Column order in the VALUES list of the batched UPDATE, with SQL casts.
  DETAIL_COLUMNS = { potential_end_date: "date", **TEXT_COLUMNS.values.index_with("text"),
                     offers_received: "integer", incumbent_small_business: "boolean" }.freeze
  # USAspending's download service sometimes fails to generate a file ("An error
  # occurred."). Retry a window with a fresh request, then move on to the next one.
  ATTEMPTS_PER_WINDOW = 2

  # Raised at the end of a run in which some windows failed; the others were saved.
  PartialFailure = Class.new(StandardError)

  Result = Data.define(:sync_run, :rows, :awards_updated, :parents_updated, :failed_windows)

  def initialize(days:, downloader: Usaspending::BulkDownload.new, naics_codes: AwardSync.naics_codes,
                 today: Date.current, logger: Rails.logger)
    @days = days
    @downloader = downloader
    @naics_codes = naics_codes
    @today = today
    @logger = logger
  end

  def call
    sync_run = SyncRun.create!(kind: "end_dates", started_at: Time.current)
    rows = awards_updated = parents_updated = 0
    failed_windows = []

    AwardSync.windows(days: @days, today: @today).each do |window_start, window_end|
      window = fetch_window(window_start, window_end)
      if window.nil?
        failed_windows << "#{window_start}..#{window_end}"
        next
      end

      rows += window[:rows]
      awards_updated += update_details(window[:details])
      parents_updated += update_parents(window[:parents])
      @logger.info("[EndDateSync] #{window_start}..#{window_end}: #{window[:details].size} awards, #{window[:parents].size} parents")
    end

    details = { rows:, awards_updated:, parents_updated:, failed_windows:, unchecked: Award.where(details_checked_at: nil).count }
    result = Result.new(sync_run:, rows:, awards_updated:, parents_updated:, failed_windows:)
    if failed_windows.any?
      message = "#{failed_windows.size} window(s) failed after #{ATTEMPTS_PER_WINDOW} attempts: #{failed_windows.join(', ')}"
      sync_run.update!(status: :failed, finished_at: Time.current, records_upserted: awards_updated, details:, error: message)
      raise PartialFailure, message
    end

    sync_run.update!(status: :succeeded, finished_at: Time.current, records_upserted: awards_updated, details:)
    @logger.info("[EndDateSync] done: #{details}")
    result
  rescue PartialFailure
    raise
  rescue StandardError => e
    sync_run&.update!(status: :failed, finished_at: Time.current, records_upserted: awards_updated.to_i,
                      details: { rows: rows.to_i }, error: "#{e.class}: #{e.message}".truncate(1000))
    raise
  end

  private

  # Downloads one window, retrying generation failures. Returns nil if every attempt
  # failed. Dropped connections (rate limiting) propagate: stop rather than push on.
  def fetch_window(window_start, window_end)
    ATTEMPTS_PER_WINDOW.times do |attempt|
      details = {}
      parents = {}
      rows = 0
      @downloader.each_contract(start_date: window_start, end_date: window_end, naics_codes: @naics_codes) do |row|
        rows += 1
        gid = row["contract_award_unique_key"].presence or next
        details[gid] = row_details(row)
        uei = row["recipient_uei"].presence
        parents[uei] = row["recipient_parent_name"].presence if uei && row["recipient_parent_name"].present?
      end
      return { rows:, details:, parents: }
    rescue Usaspending::Client::ConnectionRefused
      raise
    rescue Usaspending::BulkDownload::Error => e
      @logger.warn("[EndDateSync] #{window_start}..#{window_end} attempt #{attempt + 1} failed: #{e.message}")
    end
    nil
  end

  def row_details(row)
    TEXT_COLUMNS.to_h { |csv, column| [ column, row[csv].to_s.strip.presence ] }.merge(
      potential_end_date: parse_date(row["period_of_performance_potential_end_date"]),
      offers_received: Integer(row["number_of_offers_received"].to_s.strip, 10, exception: false),
      incumbent_small_business: BUSINESS_SIZES[row["contracting_officers_determination_of_business_size"].to_s.strip.upcase]
    )
  end

  # One UPDATE ... FROM (VALUES ...) per batch; awards not yet in our table are skipped.
  def update_details(details)
    now = Time.current
    placeholders = "(?, #{DETAIL_COLUMNS.values.map { |type| "?::#{type}" }.join(', ')})"
    assignments = DETAIL_COLUMNS.keys.map { |column| "#{column} = v.#{column}" }.join(", ")
    details.each_slice(BATCH_SIZE).sum do |batch|
      values = batch.map { |gid, attrs| Award.sanitize_sql_array([ placeholders, gid, *attrs.values_at(*DETAIL_COLUMNS.keys) ]) }.join(", ")
      Award.connection.update(Award.sanitize_sql_array([ <<~SQL, now ]))
        UPDATE awards SET #{assignments}, details_checked_at = ?
        FROM (VALUES #{values}) AS v(generated_internal_id, #{DETAIL_COLUMNS.keys.join(', ')})
        WHERE awards.generated_internal_id = v.generated_internal_id
      SQL
    end
  end

  def update_parents(parents)
    parents.group_by { |_uei, parent| parent }.sum do |parent, pairs|
      Recipient.where(uei: pairs.map(&:first)).where("parent_name IS DISTINCT FROM ?", parent).update_all(parent_name: parent)
    end
  end

  def parse_date(value)
    value.to_s[0, 10].presence&.then { |v| Date.iso8601(v) }
  rescue Date::Error
    nil
  end
end
