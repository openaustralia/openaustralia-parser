# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "logger"
require "nokogiri"
require "sentry-ruby"
require "uri"

require_relative "sa_chrome_client"
require_relative "year_by_year_fetch"

# Fetches Parliament of South Australia Hansard from the Parliament's Hansard Public API and saves every answer
# untouched under <output_dir>/orig, one folder per chamber per sitting day:
#
#   orig/sa_house_of_assembly_debates/2026-11-26/event.json         the events list's entry for the day
#   orig/sa_house_of_assembly_debates/2026-11-26/toc.json           the day's table of contents
#   orig/sa_house_of_assembly_debates/2026-11-26/subjects/2.xml     one subject, as the API sent it
#
# The API lists a year's sitting days at /api/hansard/events/{year}, a day's subjects at .../{date}/toc, and each
# subject at .../{date}/subject/{index}. The table of contents is the list of subjects: an event's subjectCount counts
# something else, and asking for a subject past the last one listed answers 404.
#
# A day is fetched again when its table of contents changes. It is fetched into a hidden staging folder beside it and
# only swapped into place once every subject has been fetched, as fetch-vic.rb does.
# See https://hansardsearch.parliament.sa.gov.au/docs/api/index.html
class SaHansardFetcher
  include YearByYearFetch

  class Error < StandardError; end

  BASE_URL = "https://hansardsearch.parliament.sa.gov.au/api/hansard"
  API_VERSION = "1.0"

  # Estimates committees have house codes too, but only the chambers are fetched.
  HOUSE_DIRECTORIES = {
    "lh" => "sa_house_of_assembly_debates",
    "uh" => "sa_legislative_council_debates"
  }.freeze

  LISTING_DIRECTORY = "sa_listings"

  RETRIES = 4

  # client: answers get(url) with [status, body]; a SaChromeClient, or a fake in specs.
  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # sleeper: called with the seconds to wait, replaced in specs.
  # check: list the days with no file yet, making no requests.
  # refetch: :all to ask for the listings and fetch every day again, or :proof to fetch again the days still a proof.
  # progress: a FetchProgress, shown for each year's days to fetch.
  # today: the last day there can be anything for, replaced in specs.
  def initialize(output_dir:, client:, delay: 1.0, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep), check: false,
                 refetch: nil, progress: nil, today: Date.today)
    @orig_dir = File.join(output_dir, "orig")
    @today = today
    @check = check
    @refetch = refetch
    @progress = progress
    @client = client
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Fetches both chambers' sitting days from from_date to to_date inclusive, and marks the days with no sitting.
  # Returns the counts. With check, only counts the days with no file yet.
  def fetch(from_date, to_date)
    fetch_years(from_date, to_date)
  end

  # Offers the year's listed days to the shared update (StateBackfill), which picks the ones to download. A day it
  # has loaded is only checked for a correction when its table of contents has changed.
  def offer_year(plan, year)
    key = year.to_s
    path = File.join(@orig_dir, LISTING_DIRECTORY, "#{key}.json")
    save_listing(path, key)
    listed_days(key, File.read(path)).each do |date, chamber, event|
      saved = File.join(day_directory(date, event), "toc.json")
      changed = -> { !File.file?(saved) || File.read(saved) != contents(date, event) }
      plan.offer(date, chamber, event, changed: changed) { fetch_chamber_day(date, event) }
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
    get("events/#{key}")
  end

  # The year's events: one for each chamber that sat. Committees are left out.
  def listed_days(key, body)
    JSON.parse(body).fetch("events").filter_map do |event|
      next unless HOUSE_DIRECTORIES.key?(event["houseCode"])

      [event_date(event), HOUSE_DIRECTORIES[event["houseCode"]], event]
    end
  rescue JSON::ParserError, KeyError, TypeError => e
    raise Error, "The events for #{key} were not what was expected: #{e.message}"
  end

  # As twfy's loader reads it, a day is a proof while any subject's reviewStage is not "published".
  def proof?(directory)
    Dir[File.join(directory, "subjects", "*.xml")].any? do |path|
      Nokogiri::XML(File.read(path)).xpath("normalize-space(/hansard/reviewStage)") != "published"
    end
  end

  def event_date(event)
    Date.iso8601(event["date"].to_s)
  rescue Date::Error
    raise Error, "The event #{event.inspect} has no date"
  end

  def day_directory(date, event)
    File.join(@orig_dir, HOUSE_DIRECTORIES.fetch(event["houseCode"]), date.to_s)
  end

  def contents(date, event)
    get("#{event['houseCode']}/#{date}/toc")
  end

  def fetch_chamber_day(date, event)
    toc = contents(date, event)
    directory = day_directory(date, event)
    saved = File.directory?(directory)

    @logger.info "#{date} #{HOUSE_DIRECTORIES[event['houseCode']]}: fetching#{refetch_reason(saved)}"
    doing = "fetching #{date} #{event['houseName'] || HOUSE_DIRECTORIES[event['houseCode']]}"
    @progress&.doing(doing)
    Sentry.with_child_span(op: "sa.fetch_day", description: "#{date} #{event['houseCode']}") do |span|
      indices = subject_indices(toc)
      span&.set_data(:subjects, indices.size)
      staging = stage_day(directory, toc, fresh: saved)
      indices.each.with_index(1) do |index, number|
        @progress&.doing("#{doing}: subject #{number} of #{indices.size}", part: (number - 1).fdiv(indices.size))
        subject(staging, date, event["houseCode"], index)
      end
      save(File.join(staging, "event.json"), JSON.pretty_generate(event))
      swap_in(staging, directory)
    end
  end

  def refetch_reason(saved)
    return "" unless saved

    { all: " again, as forced", proof: " again, it is still a proof" }.fetch(@refetch, " again")
  end

  # The subjects' indices, in the table of contents' order.
  def subject_indices(toc)
    indices = []
    walk = lambda do |node|
      case node
      when Hash
        indices << node["index"] if node["type"] == "subject" && node["index"].is_a?(Integer)
        node.each_value { |value| walk.call(value) }
      when Array
        node.each { |value| walk.call(value) }
      end
    end
    walk.call(JSON.parse(toc))
    raise Error, "The day's table of contents lists no subjects" if indices.empty?

    indices.uniq
  rescue JSON::ParserError => e
    raise Error, "The day's table of contents is not JSON: #{e.message}"
  end

  # The folder a day is fetched into. A folder left by an interrupted run is only kept for the same table of contents.
  def stage_day(directory, toc, fresh: false)
    staging = File.join(File.dirname(directory), ".#{File.basename(directory)}.partial")
    listed = File.join(staging, "toc.json")
    FileUtils.rm_rf(staging) if fresh || !(File.exist?(listed) && File.read(listed) == toc)
    FileUtils.mkdir_p(File.join(staging, "subjects"))
    save(listed, toc)
    staging
  end

  def subject(staging, date, house_code, index)
    path = File.join(staging, "subjects", "#{index}.xml")
    return if File.exist?(path)

    body = get("#{house_code}/#{date}/subject/#{index}", content_type: "text/xml")
    raise Error, "Subject #{index} of #{house_code} #{date} is not Hansard XML" unless hansard_xml?(body)

    save(path, body)
  end

  # Whether the body is a whole XML document with a hansard root, so a response cut short is never saved.
  def hansard_xml?(body)
    Nokogiri::XML(body, &:strict).root&.name == "hansard"
  rescue Nokogiri::XML::SyntaxError
    false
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

  # Writes to a temporary name first, so an interrupted run never leaves a half-written file that looks complete.
  def save(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite("#{path}.tmp", body)
    File.rename("#{path}.tmp", path)
  end

  def url(path, content_type)
    query = { contentType: content_type, "api-version" => API_VERSION }.compact
    "#{BASE_URL}/#{path}?#{URI.encode_www_form(query)}"
  end

  def get(path, content_type: nil)
    address = url(path, content_type)
    attempts = 0
    begin
      @sleeper.call(@delay) if @delay.positive?
      status, body = watched(address) { @client.get(address) }
      raise Error, "#{address} returned #{status}" unless status == 200

      body
    rescue Error, SaChromeClient::Error => e
      attempts += 1
      raise if attempts > RETRIES || !retryable?(e)

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "sa.retry", message: e.message, level: "warning",
                                                   data: { attempt: attempts, wait: wait }))
      @sleeper.call(wait)
      retry
    end
  end

  # Only server trouble, rate limiting and a browser that couldn't get an answer are worth another try. Anything else,
  # such as a 404, will not change.
  def retryable?(error)
    !error.is_a?(Error) || error.message.match?(/returned (429|5\d\d)\z/)
  end
end
