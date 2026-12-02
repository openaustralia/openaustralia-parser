# frozen_string_literal: true

require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "uri"

# Fetches NSW Parliament Hansard from the Parliament's public API and saves every response untouched under
# <output_dir>/orig, one folder per chamber per sitting day:
#
#   orig/nsw_legislative_assembly_debates/2026-11-19/event.json        the API's listing entry for the day
#   orig/nsw_legislative_assembly_debates/2026-11-19/toc.xml           the day's table of contents
#   orig/nsw_legislative_assembly_debates/2026-11-19/fragments/<id>.xml  one file per topic in the table of contents
#
# The files hold exactly what the API sent, so later code can parse them again without asking the API. The API has
# no whole-day endpoint, so a day is the table of contents plus one request for each of its topics.
# See https://www.parliament.nsw.gov.au/parliamentary-business/hansard/hansard-api
class NswHansardFetcher
  class Error < StandardError; end

  BASE_URL = "https://api.parliament.nsw.gov.au/api/hansard/search"
  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"

  HOUSE_DIRECTORIES = {
    "Legislative Assembly" => "nsw_legislative_assembly_debates",
    "Legislative Council" => "nsw_legislative_council_debates"
  }.freeze

  RETRIES = 4

  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # sleeper: called with the seconds to wait, replaced in specs.
  def initialize(output_dir:, delay: 0.5, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
    @orig_dir = File.join(output_dir, "orig")
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Fetches every chamber's sitting days from from_date to to_date inclusive. Returns how many chamber days were
  # fetched and how many were already saved and unchanged.
  def fetch(from_date, to_date)
    result = { fetched: 0, skipped: 0 }
    (from_date.year..to_date.year).each do |year|
      sitting_days(year).each do |day|
        date = Date.parse(day["date"])
        next unless (from_date..to_date).cover?(date)

        day["Events"].each do |event|
          outcome = fetch_chamber_day(date, day.merge(event).except("Events"))
          result[outcome] += 1
        end
      end
    end
    result
  end

  private

  def house_directory(chamber)
    HOUSE_DIRECTORIES.fetch(chamber) { raise Error, "Unknown NSW chamber #{chamber.inspect}" }
  end

  def day_directory(date, chamber)
    File.join(@orig_dir, house_directory(chamber), date.to_s)
  end

  # The API's listing of every sitting day in a year, newest first.
  def sitting_days(year)
    JSON.parse(get("year/#{year}"))
  rescue JSON::ParserError => e
    raise Error, "The NSW year listing for #{year} was not JSON: #{e.message}"
  end

  # Returns :fetched or :skipped. A day is complete once its event.json is written, which happens last, and is
  # fetched again if the listing has changed since, for example when a draft becomes the corrected transcript.
  def fetch_chamber_day(date, entry)
    directory = day_directory(date, entry["Chamber"])
    event_file = File.join(directory, "event.json")
    saved = File.exist?(event_file) ? JSON.parse(File.read(event_file)) : nil
    return :skipped if saved == entry

    # Keep fragments from an interrupted run, but replace everything when the listing changed.
    replace = !saved.nil?
    @logger.info "#{date} #{entry['Chamber']}: fetching#{' again, the listing changed' if replace}"

    toc = get("daily/tableofcontents/#{entry['TocDocId']}")
    save(File.join(directory, "toc.xml"), toc)
    fragment_ids(toc).each do |id|
      path = File.join(directory, "fragments", "#{id}.xml")
      next if File.exist?(path) && !replace

      save(path, get("daily/fragment/#{id}"))
    end
    save(event_file, JSON.pretty_generate(entry))
    :fetched
  end

  def fragment_ids(toc)
    Nokogiri::XML(toc).xpath("//topic[@uid]").map { |topic| topic["uid"] }.uniq
  end

  # Writes to a temporary name first, so an interrupted run never leaves a half-written file that looks complete.
  def save(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite("#{path}.tmp", body)
    File.rename("#{path}.tmp", path)
  end

  def get(path)
    uri = URI("#{BASE_URL}/#{path}")
    attempts = 0
    begin
      @sleeper.call(@delay) if @delay.positive?
      response = request(uri)
      raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, IOError, Error => e
      attempts += 1
      close_connection
      raise if attempts > RETRIES || (e.is_a?(Error) && !retryable?(e))

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      @sleeper.call(wait)
      retry
    end
  end

  # Only server trouble and rate limiting are worth another try. Anything else, such as a 400 for an unknown
  # document, will not change.
  def retryable?(error)
    error.message.match?(/returned (429|5\d\d)\z/)
  end

  # One connection is kept open for the whole run, as a new one for every request is slow.
  def request(uri)
    @http ||= Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 120)
    @http.request(Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT))
  end

  def close_connection
    @http&.finish if @http&.started?
  rescue IOError
    nil
  ensure
    @http = nil
  end
end
