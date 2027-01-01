# frozen_string_literal: true

require "json"
require "nokogiri"
require "uri"
require "zlib"

require_relative "hansard_http_client"
require_relative "state_hansard_fetcher"

# Parliament of Victoria Hansard, from the Parliament's website, for StateHansardFetcher. A day is saved as:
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
# See https://www.parliament.vic.gov.au/parliamentary-activity/hansard/hansard-debate/
class VicHansard
  Error = StateHansardFetcher::Error

  BASE_URL = "https://www.parliament.vic.gov.au"

  HOUSE_DIRECTORIES = {
    10 => "vic_legislative_assembly_debates",
    20 => "vic_legislative_council_debates"
  }.freeze

  # The listing's fields that say whether a staged day is still current. The rest, such as the PDF's address, carry a
  # path that changes whenever the site is redeployed.
  CURRENT_FIELDS = %w[id title house status].freeze

  # The listing answers at most 100 days a request, and its pages repeat and skip entries, so it is asked for one
  # month at a time, which is always fewer.
  PAGE_SIZE = 100

  DETAILS_PATH = %r{/parliamentary-activity/hansard/hansard-details/(HANSARD-[0-9-]+)}

  def code = "vic"
  def name = "Victoria"
  def delay = 0.5
  def new_client = HansardHttpClient.new
  def chambers = HOUSE_DIRECTORIES.values
  def listing_key(date) = date.strftime("%Y-%m")
  def chamber_name(entry) = entry["category"]

  def listing_url(key)
    first = Date.strptime(key, "%Y-%m")
    query = URI.encode_www_form(page: 1, pageSize: PAGE_SIZE, startDate: first.to_s, endDate: (first.next_month - 1).to_s)
    "#{BASE_URL}/api/search/debate?#{query}"
  end

  # The month's entries, both chambers. A PDF-only entry has no "Read online" link (onlineButton), so nothing to fetch.
  # A PDF-only entry for both houses at once has no house, so it is left out.
  def listed_days(key, body)
    result = JSON.parse(body)["result"]
    raise Error, "The listing for #{key} has more than #{PAGE_SIZE} days" if result["totalMatching"] > PAGE_SIZE

    result["hits"].filter_map do |entry|
      online = entry["onlineButton"]
      next if !online && entry["house"].nil?

      [online ? entry_date(entry) : pdf_date(entry), house_directory(entry), online && entry]
    end
  rescue JSON::ParserError, NoMethodError, TypeError => e
    raise Error, "The listing for #{key} was not what was expected: #{e.message}"
  end

  # Only the fields that change with a correction make a new version.
  def backfill(entry, _directory, _fetcher)
    { version: entry.slice(*CURRENT_FIELDS), draft: entry["status"] != "Final" }
  end

  # As twfy's loader reads it, a day is a proof unless the listing says Final, or while any of its pages is marked as a
  # proof.
  def proof?(directory)
    StateHansardFetcher.read_json(File.join(directory, "event.json"))&.fetch("status", nil) != "Final" ||
      Dir[File.join(directory, "pages", "*.html.gz")].any? { |path| Zlib.gunzip(File.binread(path)).include?('data-is-proof="true"') }
  end

  # The day's first page, then every other page its table of contents lists.
  def fetch_day(day)
    day.stage(JSON.generate(day.entry.slice(*CURRENT_FIELDS)))
    first = details_id(day.entry.dig("onlineButton", "href"))
    ids = contents_ids(page(day, first))
    ids.unshift(first) unless ids.include?(first)
    ids.each.with_index(1) do |id, number|
      day.doing("page #{number} of #{ids.size}", part: (number - 1).fdiv(ids.size))
      page(day, id)
    end
  end

  private

  # A PDF-only entry can cover several days, with a title such as "8–10 May 2018". Then it is placed by its first day.
  def pdf_date(entry)
    entry_date(entry)
  rescue Error
    begin
      Date.parse(entry["date1"].to_s)
    rescue Date::Error
      raise Error, "The PDF-only listing entry #{entry['id']} has no date: #{entry['date1'].inspect}"
    end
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

  # A debate page, unzipped. A page without the Hansard's proof marker, such as an error page with a success code, is
  # not saved.
  def page(day, id)
    zipped = day.file("pages/#{id}.html.gz") do
      body = day.get("#{BASE_URL}/parliamentary-activity/hansard/hansard-details/#{id}")
      raise Error, "#{id} is not a Hansard page" unless body.include?("data-is-proof=")

      Zlib.gzip(body)
    end
    Zlib.gunzip(zipped).force_encoding(Encoding::UTF_8)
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
end
