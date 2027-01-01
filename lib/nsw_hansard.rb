# frozen_string_literal: true

require "json"
require "nokogiri"

require_relative "hansard_http_client"
require_relative "state_hansard_fetcher"

# NSW Parliament Hansard, from the Parliament's public API, for StateHansardFetcher. A day is saved as:
#
#   orig/nsw_legislative_assembly_debates/2026-11-19/event.json          the API's listing entry for the day
#   orig/nsw_legislative_assembly_debates/2026-11-19/toc.xml             the day's table of contents
#   orig/nsw_legislative_assembly_debates/2026-11-19/fragments/<id>.xml  one file per topic in the table of contents
#
# The API has no whole-day endpoint, so a day is the table of contents plus one request for each of its topics.
# See https://www.parliament.nsw.gov.au/parliamentary-business/hansard/hansard-api
class NswHansard
  Error = StateHansardFetcher::Error

  BASE_URL = "https://api.parliament.nsw.gov.au/api/hansard/search"

  HOUSE_DIRECTORIES = {
    "Legislative Assembly" => "nsw_legislative_assembly_debates",
    "Legislative Council" => "nsw_legislative_council_debates"
  }.freeze

  # Topic ids name files and go into request URLs, so nothing else is accepted from the table of contents.
  TOPIC_ID = /\AHANSARD-[0-9-]+\z/

  def code = "nsw"
  def name = "New South Wales"
  def delay = 0.5
  def new_client = HansardHttpClient.new
  def chambers = HOUSE_DIRECTORIES.values
  def listing_key(date) = date.year.to_s
  def listing_url(key) = "#{BASE_URL}/year/#{key}"
  def chamber_name(entry) = entry["Chamber"]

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

  # A changed listing entry, such as a draft becoming the corrected transcript, is a new version.
  def backfill(entry, _directory, _fetcher)
    { version: entry, draft: entry.fetch("Uncorrected") }
  end

  # A day is a proof while its listing entry marks it uncorrected.
  def proof?(directory)
    StateHansardFetcher.read_json(File.join(directory, "event.json"))&.fetch("Uncorrected", nil) == true
  end

  # The table of contents, then every topic it lists, checking each is the XML it should be.
  def fetch_day(day)
    house_directory(day.entry["Chamber"])
    day.stage(JSON.generate(day.entry))
    toc = day.file("toc.xml") { get_xml(day, "daily/tableofcontents/#{day.entry['TocDocId']}", "hansard.toc", "The table of contents") }
    ids = fragment_ids(toc)
    ids.each.with_index(1) do |id, number|
      day.doing("topic #{number} of #{ids.size}", part: (number - 1).fdiv(ids.size))
      day.file("fragments/#{id}.xml") { get_xml(day, "daily/fragment/#{id}", "hansard", "Fragment #{id}") }
    end
  end

  private

  def house_directory(chamber)
    HOUSE_DIRECTORIES.fetch(chamber) { raise Error, "Unknown NSW chamber #{chamber.inspect}" }
  end

  def fragment_ids(toc)
    ids = Nokogiri::XML(toc).xpath("//topic[@uid]").map { |topic| topic["uid"] }.uniq
    raise Error, "The table of contents lists no topics" if ids.empty?

    unexpected = ids.grep_v(TOPIC_ID)
    raise Error, "The table of contents lists an unexpected topic id #{unexpected.first.inspect}" unless unexpected.empty?

    ids
  end

  # The response, once it is known to be XML with the expected root. A success with an empty body or an HTML error page
  # is not a transcript, and is not saved.
  def get_xml(day, path, root, what)
    body = day.get("#{BASE_URL}/#{path}")
    document = begin
      Nokogiri::XML(body, &:strict)
    rescue Nokogiri::XML::SyntaxError => e
      raise Error, "#{what} is not XML: #{e.message}"
    end
    raise Error, "#{what} does not start with #{root}" unless document.root&.name == root

    body
  end
end
