require "csv"

module Sam
  # Streams SAM.gov's public Contract Opportunities bulk CSV (every currently
  # active notice, ~220 MB, rebuilt nightly, no key or login). Unlike USAspending's
  # async zip download, this is a single plain HTTPS GET, so we stream it to a
  # tempfile and parse row by row (constant memory: ~30 MB on a 220 MB file).
  #
  # The column layout is undocumented, so the header is pinned and a drift fails
  # the run loudly rather than silently mapping the wrong fields.
  class BulkDownload
    CSV_URL = "https://s3.amazonaws.com/falextracts/Contract%20Opportunities/datagov/ContractOpportunitiesFullCSV.csv".freeze
    # cp1252 source; CSV transcodes to UTF-8.
    SOURCE_ENCODING = "Windows-1252:UTF-8".freeze
    EXPECTED_HEADERS = %w[
      NoticeId Title Sol# Department/Ind.Agency CGAC Sub-Tier FPDS\ Code Office AAC\ Code
      PostedDate Type BaseType ArchiveType ArchiveDate SetASideCode SetASide ResponseDeadLine
      NaicsCode ClassificationCode PopStreetAddress PopCity PopState PopZip PopCountry Active
      AwardNumber AwardDate Award$ Awardee PrimaryContactTitle PrimaryContactFullname
      PrimaryContactEmail PrimaryContactPhone PrimaryContactFax SecondaryContactTitle
      SecondaryContactFullname SecondaryContactEmail SecondaryContactPhone SecondaryContactFax
      OrganizationType State City ZipCode CountryCode AdditionalInfoLink Link Description
    ].freeze

    Error = Class.new(StandardError)
    LayoutChanged = Class.new(Error)

    def initialize(url: CSV_URL, logger: Rails.logger)
      @url = url
      @logger = logger
    end

    # Yields each opportunity row (a Hash keyed by CSV header) whose NaicsCode is in
    # naics_codes. Validates the header before yielding anything.
    def each_opportunity(naics_codes:, &block)
      return enum_for(:each_opportunity, naics_codes:) unless block

      wanted = naics_codes.to_set
      Tempfile.create([ "sam_opportunities", ".csv" ], binmode: true) do |file|
        download(file)
        file.flush
        stream_rows(file.path) do |row|
          naics = row["NaicsCode"].to_s.strip
          yield row if wanted.include?(naics)
        end
      end
    end

    private

    def download(file)
      conn.get(@url) do |req|
        req.options.on_data = proc { |chunk, _received| file.write(chunk) }
      end
    rescue Faraday::Error => e
      raise Error, "SAM bulk download failed: #{e.class}: #{e.response_status || e.message}"
    end

    def stream_rows(path)
      verify_header(path)
      count = 0
      CSV.foreach(path, headers: true, encoding: SOURCE_ENCODING, liberal_parsing: true) do |row|
        count += 1
        yield row
      rescue CSV::MalformedCSVError => e
        @logger.warn("[Sam::BulkDownload] skipped malformed row ~#{count}: #{e.message}")
      end
      @logger.info("[Sam::BulkDownload] streamed #{count} rows")
    end

    def verify_header(path)
      header = File.open(path, "r:#{SOURCE_ENCODING}") { |f| CSV.parse_line(f.readline) }
      return if header == EXPECTED_HEADERS

      missing = EXPECTED_HEADERS - header
      extra = header - EXPECTED_HEADERS
      raise LayoutChanged, "SAM CSV header changed (missing: #{missing.inspect}, unexpected: #{extra.inspect}); " \
                           "the column mapping must be reviewed before trusting a sync."
    end

    def conn
      @conn ||= Faraday.new do |f|
        f.request :retry, max: 3, interval: 2, backoff_factor: 2, methods: %i[get],
                          exceptions: Faraday::Retry::Middleware::DEFAULT_EXCEPTIONS + [ Faraday::ConnectionFailed, Faraday::SSLError ]
        f.response :raise_error
        f.options.timeout = 300
        f.options.open_timeout = 10
      end
    end
  end
end
