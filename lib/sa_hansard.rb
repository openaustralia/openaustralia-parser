# frozen_string_literal: true

require "date"
require "json"
require "nokogiri"
require "uri"

require_relative "state_hansard_fetcher"

# Parliament of South Australia Hansard, from the Parliament's Hansard Public API, for StateHansardFetcher. The
# Parliament's firewall only lets a browser through, so it is asked through a headless Chrome (see
# lib/sa_chrome_client.rb). A day is saved as:
#
#   orig/sa_house_of_assembly_debates/2026-11-26/event.json         the events list's entry for the day
#   orig/sa_house_of_assembly_debates/2026-11-26/toc.json           the day's table of contents
#   orig/sa_house_of_assembly_debates/2026-11-26/subjects/2.xml     one subject, as the API sent it
#
# The API lists a year's sitting days at /api/hansard/events/{year}, a day's subjects at .../{date}/toc, and each
# subject at .../{date}/subject/{index}. The table of contents is the list of subjects: an event's subjectCount counts
# something else, and asking for a subject past the last one listed answers 404.
# See https://hansardsearch.parliament.sa.gov.au/docs/api/index.html
class SaHansard
  Error = StateHansardFetcher::Error

  BASE_URL = "https://hansardsearch.parliament.sa.gov.au/api/hansard"
  API_VERSION = "1.0"

  # Estimates committees have house codes too, but only the chambers are fetched.
  HOUSE_DIRECTORIES = {
    "lh" => "sa_house_of_assembly_debates",
    "uh" => "sa_legislative_council_debates"
  }.freeze

  def code = "sa"
  def name = "South Australia"
  def delay = 1.0
  def chambers = HOUSE_DIRECTORIES.values
  def listing_key(date) = date.year.to_s
  def listing_url(key) = url("events/#{key}")
  def chamber_name(entry) = entry["houseName"] || HOUSE_DIRECTORIES[entry["houseCode"]]

  def new_client
    require_relative "sa_chrome_client"
    SaChromeClient.new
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

  # The events list doesn't show a correction, so a loaded day is checked for a changed table of contents.
  def backfill(entry, directory, fetcher)
    saved = File.join(directory, "toc.json")
    toc = url("#{entry['houseCode']}/#{event_date(entry)}/toc")
    { version: entry, changed: -> { !File.file?(saved) || File.read(saved) != fetcher.get(toc) } }
  end

  # As twfy's loader reads it, a day is a proof while any subject's reviewStage is not "published".
  def proof?(directory)
    Dir[File.join(directory, "subjects", "*.xml")].any? do |path|
      Nokogiri::XML(File.read(path)).xpath("normalize-space(/hansard/reviewStage)") != "published"
    end
  end

  # The table of contents, then every subject it lists. A staged day is only kept for the same table of contents.
  def fetch_day(day)
    house = day.entry["houseCode"]
    toc = day.get(url("#{house}/#{day.date}/toc"))
    indices = subject_indices(toc)
    day.stage(toc)
    day.save("toc.json", toc)
    indices.each.with_index(1) do |index, number|
      day.doing("subject #{number} of #{indices.size}", part: (number - 1).fdiv(indices.size))
      day.file("subjects/#{index}.xml") do
        body = day.get(url("#{house}/#{day.date}/subject/#{index}", "text/xml"))
        raise Error, "Subject #{index} of #{house} #{day.date} is not Hansard XML" unless hansard_xml?(body)

        body
      end
    end
  end

  private

  def url(path, content_type = nil)
    query = { contentType: content_type, "api-version" => API_VERSION }.compact
    "#{BASE_URL}/#{path}?#{URI.encode_www_form(query)}"
  end

  def event_date(event)
    Date.iso8601(event["date"].to_s)
  rescue Date::Error
    raise Error, "The event #{event.inspect} has no date"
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

  # Whether the body is a whole XML document with a hansard root, so a response cut short is never saved.
  def hansard_xml?(body)
    Nokogiri::XML(body, &:strict).root&.name == "hansard"
  rescue Nokogiri::XML::SyntaxError
    false
  end
end
