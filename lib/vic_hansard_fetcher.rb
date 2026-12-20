# frozen_string_literal: true

require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "openssl"
require "sentry-ruby"
require "uri"
require "zlib"

# Fetches Parliament of Victoria Hansard from the Parliament's website and saves every response untouched under
# <output_dir>/orig, one folder per chamber per sitting day:
#
#   orig/vic_legislative_assembly_debates/2026-09-24/event.json                 the listing's entry for the day
#   orig/vic_legislative_assembly_debates/2026-09-24/pages/HANSARD-1-2.html.gz  one page per debate, as the site sent it
#
# Each page is gzipped, as most of it is the site's own menus and scripts: a day is about 15 MB as sent and 2.5 MB
# gzipped. Unzipped, a page is exactly what the site sent.
#
# The Parliament has no documented API. Its "Hansard debate" page lists sitting days from /api/search/debate, which
# returns JSON, and each day is read online as a set of pages, one per debate, each carrying the day's table of
# contents. Days before 19 December 2018 are only published as PDF, so they have no "Read online" link and are skipped.
#
# A day is fetched into a hidden staging folder beside it and only swapped into place once every page in its table of
# contents has been fetched and checked, as fetch-nsw.rb does.
# See https://www.parliament.vic.gov.au/parliamentary-activity/hansard/hansard-debate/
class VicHansardFetcher
  class Error < StandardError; end

  BASE_URL = "https://www.parliament.vic.gov.au"
  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"

  HOUSE_DIRECTORIES = {
    10 => "vic_legislative_assembly_debates",
    20 => "vic_legislative_council_debates"
  }.freeze

  # The listing's fields that say whether a saved day is still current. The rest, such as the PDF's address, carry a
  # path that changes whenever the site is redeployed, which would otherwise fetch every day again.
  CURRENT_FIELDS = %w[id title house status].freeze

  # The listing answers at most 100 days a request, and its pages repeat and skip entries, so it is asked for one
  # month at a time, which is always fewer.
  PAGE_SIZE = 100

  RETRIES = 4

  # Trouble with the connection, which a later try can get past.
  NETWORK_ERRORS = [
    Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError, IOError
  ].freeze

  DETAILS_PATH = %r{/parliamentary-activity/hansard/hansard-details/(HANSARD-[0-9-]+)}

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
  # fetched, how many were already saved and unchanged, and how many are only published as PDF. With check, only
  # counts the days with no folder yet.
  def fetch(from_date, to_date)
    result = @check ? { missing: 0, skipped: 0, pdf_only: 0 } : { fetched: 0, skipped: 0, pdf_only: 0 }
    months(from_date, to_date).group_by { |first, _| first.year }.each do |year, months|
      days = months.flat_map do |first, last|
        sitting_days(first, last).filter_map do |entry|
          date = entry_date(entry)
          next unless (from_date..to_date).cover?(date)

          result[:pdf_only] += 1 unless entry["onlineButton"]
          [date, entry] if entry["onlineButton"]
        end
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

  # Returns :fetch or :skipped, or with check :missing or :skipped. A day is complete when its folder's event.json
  # matches the listing's entry, and is fetched again when the listing has changed since, for example when a proof
  # becomes the final transcript. A check only looks for the file.
  def assess(date, entry)
    directory = day_directory(date, entry)
    path = File.join(directory, "event.json")
    return check(date, house_directory(entry), path) if @check

    saved = read_json(path)
    saved && current(saved) == current(entry) && !refetch?(directory, saved) ? skip(date, house_directory(entry)) : :fetch
  end

  # The first and last day of each month the range touches, clipped to the range.
  def months(from_date, to_date)
    starts = []
    month = Date.new(from_date.year, from_date.month, 1)
    while month <= to_date
      starts << [[month, from_date].max, [month.next_month - 1, to_date].min]
      month = month.next_month
    end
    starts
  end

  # The listing's entries for the days from first to last, both chambers.
  def sitting_days(first, last)
    query = URI.encode_www_form(page: 1, pageSize: PAGE_SIZE, startDate: first.to_s, endDate: last.to_s)
    result = JSON.parse(get("/api/search/debate?#{query}"))["result"]
    raise Error, "The listing for #{first} to #{last} has more than #{PAGE_SIZE} days" if result["totalMatching"] > PAGE_SIZE

    result["hits"]
  rescue JSON::ParserError, NoMethodError, TypeError => e
    raise Error, "The listing for #{first} to #{last} was not what was expected: #{e.message}"
  end

  # The sitting date. The title is the date as the Parliament prints it, such as "24 September 2026".
  def entry_date(entry)
    Date.strptime(entry["title"], "%d %B %Y")
  rescue Date::Error, TypeError
    raise Error, "The listing entry #{entry['id']} has no date in its title: #{entry['title'].inspect}"
  end

  def house_directory(entry)
    HOUSE_DIRECTORIES.fetch(entry["house"]) { raise Error, "Unknown Victorian house #{entry['house'].inspect}" }
  end

  def day_directory(date, entry)
    File.join(@orig_dir, house_directory(entry), date.to_s)
  end

  def fetch_chamber_day(date, entry)
    directory = day_directory(date, entry)
    saved = read_json(File.join(directory, "event.json"))
    unchanged = saved && current(saved) == current(entry)
    @logger.info "#{date} #{house_directory(entry)}: fetching#{refetch_reason(saved, unchanged)}"
    Sentry.with_child_span(op: "vic.fetch_day", description: "#{date} #{entry['category']}") do |span|
      span&.set_data(:refetch, !saved.nil?)
      staging = stage_day(directory, entry, fresh: unchanged)
      ids = fetch_into(staging, entry)
      span&.set_data(:pages, ids.size)
      remove_unlisted_pages(staging, ids)
      save(File.join(staging, "event.json"), JSON.pretty_generate(entry))
      File.delete(File.join(staging, "listing.json"))
      swap_in(staging, directory)
    end
  end

  # Whether to fetch a saved, unchanged day again. As twfy's loader reads it, a day is a proof unless the listing says
  # Final, or while any of its pages is marked as a proof.
  def refetch?(directory, saved)
    return true if @refetch == :all
    return false unless @refetch == :proof

    saved["status"] != "Final" ||
      Dir[File.join(directory, "pages", "*.html.gz")].any? { |path| Zlib.gunzip(File.binread(path)).include?('data-is-proof="true"') }
  end

  def refetch_reason(saved, unchanged)
    return "" unless saved
    return " again, the listing changed" unless unchanged

    @refetch == :all ? " again, as forced" : " again, it is still a proof"
  end

  def skip(date, house)
    @logger.info "#{date} #{house}: skipping, we already have it"
    :skipped
  end

  def check(date, house, path)
    return :skipped if File.exist?(path)

    @logger.info "#{date} #{house}: missing"
    :missing
  end

  def current(entry)
    entry.slice(*CURRENT_FIELDS)
  end

  # The folder a day is fetched into. A folder left by an interrupted run is only kept for the same listing entry, as
  # its pages could otherwise be a proof that has since been corrected. A fresh fetch keeps none.
  def stage_day(directory, entry, fresh: false)
    staging = File.join(File.dirname(directory), ".#{File.basename(directory)}.partial")
    listing = File.join(staging, "listing.json")
    saved = read_json(listing)
    FileUtils.rm_rf(staging) if fresh || !(saved && current(saved) == current(entry))
    FileUtils.mkdir_p(File.join(staging, "pages"))
    save(listing, JSON.pretty_generate(entry))
    staging
  end

  # Fetches the day's first page, then every other page its table of contents lists that the staging folder does not
  # have yet. Returns the pages' ids, in the table of contents' order.
  def fetch_into(staging, entry)
    first = details_id(entry.dig("onlineButton", "href"))
    first_page = page(staging, first)
    ids = contents_ids(first_page)
    ids.unshift(first) unless ids.include?(first)
    ids.each { |id| page(staging, id) }
    ids
  end

  # A page from the staging folder, fetching and saving it first if it is not there.
  def page(staging, id)
    path = File.join(staging, "pages", "#{id}.html.gz")
    return Zlib.gunzip(File.binread(path)).force_encoding(Encoding::UTF_8) if File.exist?(path)

    body = get_page(id)
    save(path, Zlib.gzip(body))
    body
  end

  def details_id(href)
    href.to_s[DETAILS_PATH, 1] or raise Error, "#{href.inspect} is not a Hansard page"
  end

  # The ids of the pages the table of contents links to, in order, each once.
  def contents_ids(body)
    links = Nokogiri::HTML(body).css("table-of-contents a[href]").filter_map { |a| a["href"][DETAILS_PATH, 1] }
    raise Error, "The day's table of contents lists no pages" if links.empty?

    links.uniq
  end

  def remove_unlisted_pages(staging, ids)
    Dir.children(File.join(staging, "pages")).each do |file|
      File.delete(File.join(staging, "pages", file)) unless ids.include?(File.basename(file, ".html.gz"))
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

  # A debate page, once it is known to be one. A page without the Hansard's proof marker, such as an error page with a
  # success code, is not saved.
  def get_page(id)
    body = get("/parliamentary-activity/hansard/hansard-details/#{id}")
    raise Error, "#{id} is not a Hansard page" unless body.include?("data-is-proof=")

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
    uri = URI("#{BASE_URL}#{path}")
    attempts = 0
    begin
      @sleeper.call(@delay) if @delay.positive?
      response = timed_request(uri, path)
      raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      String.new(response.body, encoding: Encoding::UTF_8)
    rescue *NETWORK_ERRORS, Error => e
      attempts += 1
      close_connection
      raise if attempts > RETRIES || (e.is_a?(Error) && !retryable?(e))

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "vic.retry", message: e.message, level: "warning",
                                                   data: { attempt: attempts, wait: wait }))
      @sleeper.call(wait)
      retry
    end
  end

  # Only server trouble and rate limiting are worth another try. Anything else, such as a 404, will not change.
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
