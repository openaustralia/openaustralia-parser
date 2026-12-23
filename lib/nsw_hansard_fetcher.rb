# frozen_string_literal: true

require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "openssl"
require "sentry-ruby"
require "uri"

require_relative "year_by_year_fetch"

# Fetches NSW Parliament Hansard from the Parliament's public API and saves every response untouched under
# <output_dir>/orig, one folder per chamber per sitting day:
#
#   orig/nsw_legislative_assembly_debates/2026-11-19/event.json        the API's listing entry for the day
#   orig/nsw_legislative_assembly_debates/2026-11-19/toc.xml           the day's table of contents
#   orig/nsw_legislative_assembly_debates/2026-11-19/fragments/<id>.xml  one file per topic in the table of contents
#
# The files hold exactly what the API sent, so later code can parse them again without asking the API. The API has
# no whole-day endpoint, so a day is the table of contents plus one request for each of its topics.
#
# A day is fetched into a hidden staging folder beside it (.2026-11-19.partial) and only swapped into place once the
# table of contents and every topic have been fetched and checked. So a day folder is either complete and current,
# or not there, and an interrupted run, a bad response or a correction can never leave a mix of old and new files.
# See https://www.parliament.nsw.gov.au/parliamentary-business/hansard/hansard-api
class NswHansardFetcher
  include YearByYearFetch

  class Error < StandardError; end

  BASE_URL = "https://api.parliament.nsw.gov.au/api/hansard/search"
  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"

  HOUSE_DIRECTORIES = {
    "Legislative Assembly" => "nsw_legislative_assembly_debates",
    "Legislative Council" => "nsw_legislative_council_debates"
  }.freeze

  LISTING_DIRECTORY = "nsw_listings"

  RETRIES = 4

  # Topic ids name files and go into request URLs, so nothing else is accepted from the table of contents.
  TOPIC_ID = /\AHANSARD-[0-9-]+\z/

  # Trouble with the connection, which a later try can get past.
  NETWORK_ERRORS = [
    Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError, IOError
  ].freeze

  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # sleeper: called with the seconds to wait, replaced in specs.
  # check: list the days with no file yet, making no requests.
  # refetch: :all to ask for the listings and fetch every day again, or :proof to fetch again the days still a proof.
  # progress: a FetchProgress, shown for each year's days to fetch.
  # today: the last day there can be anything for, replaced in specs.
  def initialize(output_dir:, delay: 0.5, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep), check: false,
                 refetch: nil, progress: nil, today: Date.today)
    @orig_dir = File.join(output_dir, "orig")
    @today = today
    @check = check
    @refetch = refetch
    @progress = progress
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Fetches every chamber's sitting days from from_date to to_date inclusive, and marks the days with no sitting.
  # Returns the counts. With check, only counts the days with no file yet.
  def fetch(from_date, to_date)
    fetch_years(from_date, to_date)
  end

  # Offers the year's listed days to the shared update (StateBackfill), which picks the ones to download.
  def offer_year(plan, year)
    key = year.to_s
    path = File.join(@orig_dir, LISTING_DIRECTORY, "#{key}.json")
    save_listing(path, key)
    listed_days(key, File.read(path)).each do |date, chamber, entry|
      next unless entry

      plan.offer(date, chamber, entry, draft: entry.fetch("Uncorrected")) { fetch_chamber_day(date, entry) }
    end
  end

  private

  def chambers
    HOUSE_DIRECTORIES.values
  end

  def listing_key(date)
    date.year.to_s
  end

  def request_listing(key)
    get("year/#{key}")
  end

  # The API's listing of every sitting day in a year: one entry for each chamber that sat. The earlier sittings are
  # only published as PDF, with no table of contents, so there is nothing to fetch.
  def listed_days(key, body)
    JSON.parse(body).flat_map do |day|
      date = Date.parse(day["date"])
      day["Events"].map do |event|
        entry = day.merge(event).except("Events")
        [date, house_directory(event["Chamber"]), entry["TocDocId"].to_s.empty? ? nil : entry]
      end
    end
  rescue JSON::ParserError => e
    raise Error, "The NSW year listing for #{key} was not JSON: #{e.message}"
  end

  # A day is a proof while its listing entry marks it uncorrected.
  def proof?(directory)
    read_json(File.join(directory, "event.json"))&.fetch("Uncorrected", nil) == true
  end

  def house_directory(chamber)
    HOUSE_DIRECTORIES.fetch(chamber) { raise Error, "Unknown NSW chamber #{chamber.inspect}" }
  end

  def day_directory(date, chamber)
    File.join(@orig_dir, house_directory(chamber), date.to_s)
  end

  def fetch_chamber_day(date, entry)
    directory = day_directory(date, entry["Chamber"])
    saved = File.directory?(directory)
    @logger.info "#{date} #{entry['Chamber']}: fetching#{refetch_reason(saved)}"
    @doing = "fetching #{date} #{entry['Chamber']}"
    @progress&.doing(@doing)
    Sentry.with_child_span(op: "nsw.fetch_day", description: "#{date} #{entry['Chamber']}") do |span|
      span&.set_data(:refetch, saved)
      staging = stage_day(directory, entry, fresh: saved)
      ids = fetch_into(staging, entry)
      span&.set_data(:fragments, ids.size)
      remove_unlisted_fragments(staging, ids)
      save(File.join(staging, "event.json"), JSON.pretty_generate(entry))
      File.delete(File.join(staging, "listing.json"))
      swap_in(staging, directory)
    end
  end

  def refetch_reason(saved)
    return "" unless saved

    { all: " again, as forced", proof: " again, it is still a proof" }.fetch(@refetch, " again")
  end

  # The folder a day is fetched into. A folder left by an interrupted run is only kept for the same listing entry, as
  # its fragments could otherwise be a draft that has since been corrected. A fresh fetch keeps none.
  def stage_day(directory, entry, fresh: false)
    staging = File.join(File.dirname(directory), ".#{File.basename(directory)}.partial")
    listing = File.join(staging, "listing.json")
    FileUtils.rm_rf(staging) if fresh || read_json(listing) != entry
    FileUtils.mkdir_p(File.join(staging, "fragments"))
    save(listing, JSON.pretty_generate(entry))
    staging
  end

  # Fetches the table of contents and every topic it lists that the staging folder does not have yet, checking each is
  # the XML it should be. Returns the topics' ids.
  def fetch_into(staging, entry)
    toc = get_xml("daily/tableofcontents/#{entry['TocDocId']}", "hansard.toc", "The table of contents")
    ids = fragment_ids(toc)
    save(File.join(staging, "toc.xml"), toc)
    ids.each.with_index(1) do |id, number|
      @progress&.doing("#{@doing}: topic #{number} of #{ids.size}", part: (number - 1).fdiv(ids.size))
      path = File.join(staging, "fragments", "#{id}.xml")
      save(path, get_xml("daily/fragment/#{id}", "hansard", "Fragment #{id}")) unless File.exist?(path)
    end
    ids
  end

  def fragment_ids(toc)
    ids = Nokogiri::XML(toc).xpath("//topic[@uid]").map { |topic| topic["uid"] }.uniq
    raise Error, "The table of contents lists no topics" if ids.empty?

    unexpected = ids.grep_v(TOPIC_ID)
    raise Error, "The table of contents lists an unexpected topic id #{unexpected.first.inspect}" unless unexpected.empty?

    ids
  end

  def remove_unlisted_fragments(staging, ids)
    Dir.children(File.join(staging, "fragments")).each do |file|
      File.delete(File.join(staging, "fragments", file)) unless ids.include?(File.basename(file, ".xml"))
    end
  end

  # Puts the finished folder in place of the day's folder, if it has one. The old folder is moved aside first and put
  # back if the swap fails, so there is always a complete day to read.
  def swap_in(staging, directory)
    old = "#{staging}.old"
    FileUtils.rm_rf(old)
    File.rename(directory, old) if File.exist?(directory)
    begin
      File.rename(staging, directory)
    rescue SystemCallError
      File.rename(old, directory) if File.exist?(old)
      raise
    end
    FileUtils.rm_rf(old)
  end

  # The response, once it is known to be XML with the expected root. A success with an empty body or an HTML error page
  # is not a transcript, and is not saved.
  def get_xml(path, root, what)
    body = get(path)
    document = begin
      Nokogiri::XML(body, &:strict)
    rescue Nokogiri::XML::SyntaxError => e
      raise Error, "#{what} is not XML: #{e.message}"
    end
    raise Error, "#{what} does not start with #{root}" unless document.root&.name == root

    body
  end

  def read_json(path)
    File.exist?(path) ? JSON.parse(File.read(path)) : nil
  rescue JSON::ParserError
    nil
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
      response = timed_request(uri, path)
      raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue *NETWORK_ERRORS, Error => e
      attempts += 1
      close_connection
      raise if attempts > RETRIES || (e.is_a?(Error) && !retryable?(e))

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "nsw.retry", message: e.message, level: "warning",
                                                   data: { attempt: attempts, wait: wait }))
      @sleeper.call(wait)
      retry
    end
  end

  # Only server trouble and rate limiting are worth another try. Anything else, such as a 400 for an unknown
  # document, will not change.
  def retryable?(error)
    error.message.match?(/returned (429|5\d\d)\z/)
  end

  def timed_request(uri, path)
    response = nil
    Sentry.with_child_span(op: "http.client", description: "GET #{path}") do |span|
      response = watched(uri.to_s) { request(uri) }
      span&.set_http_status(response.code.to_i)
    end
    response
  end

  # One connection is kept open for the whole run, as a new one for every request is slow.
  def request(uri)
    @http ||= Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 30)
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
