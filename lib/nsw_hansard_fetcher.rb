# frozen_string_literal: true

require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "openssl"
require "sentry-ruby"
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
#
# A day is fetched into a hidden staging folder beside it (.2026-11-19.partial) and only swapped into place once the
# table of contents and every topic have been fetched and checked. So a day folder is either complete and current,
# or not there, and an interrupted run, a bad response or a correction can never leave a mix of old and new files.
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

  # Trouble with the connection, which a later try can get past.
  NETWORK_ERRORS = [
    Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError, IOError
  ].freeze

  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # sleeper: called with the seconds to wait, replaced in specs.
  # check: list the days that are missing or out of date instead of fetching them.
  # refetch: :all to fetch every day again, or :proof to fetch again the days saved as a proof, even when unchanged.
  # progress: a FetchProgress, shown for each year's days to fetch.
  def initialize(output_dir:, delay: 0.5, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep), check: false,
                 refetch: nil, progress: nil)
    @orig_dir = File.join(output_dir, "orig")
    @check = check
    @refetch = refetch
    @progress = progress
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Fetches every chamber's sitting days from from_date to to_date inclusive. Returns how many chamber days were
  # fetched and how many were already saved and unchanged. With check, only counts the days with no folder yet.
  def fetch(from_date, to_date)
    result = @check ? { missing: 0, skipped: 0 } : { fetched: 0, skipped: 0 }
    (from_date.year..to_date.year).each do |year|
      days = sitting_days(year).reverse.flat_map do |day|
        date = Date.parse(day["date"])
        next [] unless (from_date..to_date).cover?(date)

        day["Events"].map { |event| [date, day.merge(event).except("Events")] }
      end
      fetch_year(year, days, result)
    end
    result
  end

  private

  # Decides every chamber day of the year before fetching any, so the year's progress bar knows how many to fetch.
  def fetch_year(year, days, result)
    todo = days.select do |date, entry|
      outcome = assess(date, entry)
      result[outcome] += 1 unless outcome == :fetch
      outcome == :fetch
    end
    return if @check || days.empty?

    @logger.info "#{year}: #{todo.size} chamber days to fetch, #{days.size - todo.size} we already have"
    @progress&.start(year.to_s, todo.size)
    todo.each do |date, entry|
      fetch_chamber_day(date, entry)
      result[:fetched] += 1
      @progress&.step
    end
  ensure
    @progress&.finish
  end

  # Returns :fetch or :skipped, or with check :missing or :skipped. A day is complete when its folder's event.json is
  # the listing's entry, and is fetched again when the listing has changed since, for example when a draft becomes the
  # corrected transcript. A check only looks for the file.
  def assess(date, entry)
    path = File.join(day_directory(date, entry["Chamber"]), "event.json")
    return check(date, entry["Chamber"], path) if @check

    saved = read_json(path)
    saved == entry && !refetch?(saved) ? skip(date, entry["Chamber"]) : :fetch
  end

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

  def fetch_chamber_day(date, entry)
    directory = day_directory(date, entry["Chamber"])
    saved = read_json(File.join(directory, "event.json"))
    unchanged = saved == entry
    @logger.info "#{date} #{entry['Chamber']}: fetching#{refetch_reason(saved, unchanged)}"
    Sentry.with_child_span(op: "nsw.fetch_day", description: "#{date} #{entry['Chamber']}") do |span|
      span&.set_data(:refetch, !saved.nil?)
      staging = stage_day(directory, entry, fresh: unchanged)
      ids = fetch_into(staging, entry)
      span&.set_data(:fragments, ids.size)
      remove_unlisted_fragments(staging, ids)
      save(File.join(staging, "event.json"), JSON.pretty_generate(entry))
      File.delete(File.join(staging, "listing.json"))
      swap_in(staging, directory)
    end
  end

  # Whether to fetch a saved, unchanged day again. A day is a proof while the listing marks it uncorrected.
  def refetch?(saved)
    @refetch == :all || (@refetch == :proof && saved["Uncorrected"] == true)
  end

  def refetch_reason(saved, unchanged)
    return "" unless saved
    return " again, the listing changed" unless unchanged

    @refetch == :all ? " again, as forced" : " again, it is still a proof"
  end

  def skip(date, chamber)
    @logger.info "#{date} #{chamber}: skipping, we already have it"
    :skipped
  end

  def check(date, chamber, path)
    return :skipped if File.exist?(path)

    @logger.info "#{date} #{chamber}: missing"
    :missing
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
    ids.each do |id|
      path = File.join(staging, "fragments", "#{id}.xml")
      save(path, get_xml("daily/fragment/#{id}", "hansard", "Fragment #{id}")) unless File.exist?(path)
    end
    ids
  end

  def fragment_ids(toc)
    ids = Nokogiri::XML(toc).xpath("//topic[@uid]").map { |topic| topic["uid"] }.uniq
    raise Error, "The table of contents lists no topics" if ids.empty?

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
      response = request(uri)
      span&.set_http_status(response.code.to_i)
    end
    response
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
