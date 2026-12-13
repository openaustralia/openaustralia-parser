# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "uri"

# Builds the South Australian members files, data/sa/people.csv and data/sa/members.csv, from the Parliament of South
# Australia's members list and each member's page on its website.
#
# The members list is the JSON the Parliament's own list page reads (membersapp.parliament.sa.gov.au/api/members), one
# entry a person. Its pm_Id is the key: the Hansard API names every speaker by the same number, and the member's page
# is /Search/Member?type=member&id=<pm_Id>. Neither is behind the firewall that guards the Hansard API.
#
# A member's page has an "Electoral History" section with a row for each period, already split where the district,
# house or party changed, with the reason the period ended. Some pages end with a row that is no period at all: its
# house is blank and its district holds the reason the last period ended. A few repeat a period with no start date.
class SaMembersFetcher
  class Error < StandardError; end

  LIST_URL = "https://membersapp.parliament.sa.gov.au/api/members"
  MEMBER_URL = "https://www.parliament.sa.gov.au/Search/Member?type=member&id="
  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"
  ID_OFFSET = 5_000_000

  # The search the list page sends for everyone, current and former.
  EVERYONE = { firstname: nil, lastname: nil, party: nil, house: nil, electorate: nil, portfolio: nil, parliament: nil,
               formerMembers: 1, memberType: "All", speakerPremierFilter: nil }.freeze

  CHAMBERS = ["House of Assembly", "Legislative Council"].freeze

  # Why a period ended, as twfy's members files code it. Any other reason is left blank, which twfy reads as unknown.
  REASONS = {
    "Not Re-elected" => "general_election_standing",
    "Retired" => "retired",
    "Changed Party" => "changed_party",
    "Changed Seat" => "general_election",
    "Moved House" => "general_election",
    "Boundary Redistribution" => "general_election",
    "Resigned" => "resigned",
    "Seated Federal Parliament" => "resigned",
    "Deceased" => "died",
    "Unseated" => "declared_void",
    "Accepted Office" => "disqualified",
    "Failure to Attend" => "disqualified",
    "Seat Vacated by Absence without Leave" => "disqualified",
    "Seat Vacated by Act" => "disqualified",
    "Council Expired by Law" => "dissolution"
  }.freeze

  Stint = Struct.new(:chamber, :electorate, :party, :entered, :left, :reason, keyword_init: true)
  Person = Struct.new(:id, :title, :first_name, :last_name, :url, :stints, keyword_init: true)

  # cache_dir: where the list and each member's page are kept once fetched, so a second run reads them from there.
  def initialize(cache_dir:, delay: 0.5, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
    @cache_dir = cache_dir
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Returns the people whose periods could be read, and the entries that need a person to check them, each a hash with
  # a name, an address and a reason.
  def fetch
    people = []
    review = []
    listing.each do |entry|
      person = person(entry)
      reason = problem(person)
      if reason
        review << { name: "#{person.first_name} #{person.last_name}", url: person.url, reason: reason }
      else
        people << person
      end
    end
    [people.sort_by(&:id), review]
  end

  # Writes people.csv, members.csv and review.csv into a folder.
  def self.write(directory, people, review)
    FileUtils.mkdir_p(directory)
    CSV.open(File.join(directory, "people.csv"), "w") do |csv|
      csv << ["sa id", "title", "first name", "last name"]
      people.each { |p| csv << [p.id, p.title, p.first_name, p.last_name] }
    end
    CSV.open(File.join(directory, "members.csv"), "w") do |csv|
      csv << ["member id", "sa id", "name", "chamber", "electorate", "party", "date of election", "type of election",
              "date ceased to be a member", "reason"]
      people.each { |p| member_rows(p).each { |row| csv << row } }
    end
    CSV.open(File.join(directory, "review.csv"), "w") do |csv|
      csv << %w[name url reason]
      review.each { |r| csv << [r[:name], r[:url], r[:reason]] }
    end
  end

  # One members.csv row for each period, with member ids as data/sa's documentation describes them: 1 for a first
  # period in the Assembly, 2 for a first in the Council, and 3 to 9 for the rest. A period that follows a change of
  # party started with that change.
  def self.member_rows(person)
    used = { "House of Assembly" => false, "Legislative Council" => false }
    later = 3
    person.stints.each_with_index.map do |stint, i|
      entered = i.positive? && REASONS[person.stints[i - 1].reason] == "changed_party" ? "changed_party" : ""
      digit = if used[stint.chamber]
                (later += 1) - 1
              else
                used[stint.chamber] = true
                stint.chamber == "House of Assembly" ? 1 : 2
              end
      [ID_OFFSET + (person.id * 10) + digit, person.id, "#{person.first_name} #{person.last_name}".strip, stint.chamber,
       stint.electorate, stint.party, format_date(stint.entered), entered, format_date(stint.left),
       REASONS.fetch(stint.reason, "")]
    end
  end

  def self.format_date(date)
    date ? "#{date.day}.#{date.month}.#{date.year}" : ""
  end

  private

  # Says why a person needs checking by hand, if they do, after tidying their periods.
  def problem(person)
    return "the page lists no electoral history" if person.stints.empty?
    return "a period has no date it started" if person.stints.any? { |s| s.entered.nil? }

    unknown = person.stints.map(&:chamber).uniq - CHAMBERS
    return "a period is in #{unknown.join(', ')}" if unknown.any?
    return "more than nine periods, combine some by hand" if person.stints.size > 9

    end_before_next(person)
    nil
  end

  # The pages end a period on the day the next starts when only the party changed, so each period ends the day before
  # the next one starts, as no one can be a member twice on one day.
  def end_before_next(person)
    person.stints = person.stints.sort_by(&:entered)
    person.stints.each_cons(2) do |earlier, later|
      earlier.left = later.entered - 1 if earlier.left.nil? || earlier.left >= later.entered
    end
  end

  def listing
    entries = JSON.parse(cached("list.json") { post(LIST_URL, EVERYONE) })
    raise Error, "The members list is not a list" unless entries.is_a?(Array)

    @logger.info "#{entries.size} people in the members list"
    entries
  rescue JSON::ParserError => e
    raise Error, "The members list is not JSON: #{e.message}"
  end

  def person(entry)
    id = Integer(entry["pm_Id"])
    url = MEMBER_URL + id.to_s
    document = Nokogiri::HTML(cached("#{id}.html") { get(url) })
    Person.new(id: id, title: title(entry["pm_Title"]), first_name: entry["pm_FirstName"].to_s.strip,
               last_name: last_name(entry["pm_LastName"]), url: url, stints: stints(document))
  end

  # The list puts honours after the last name, such as "Lawson RFD KC", which members.csv leaves out.
  def last_name(text)
    words = text.to_s.split
    words.pop while words.size > 1 && words.last.match?(/\A[A-Z]{2,5}\z/)
    words.join(" ")
  end

  # Written "The Hon", as the NSW members files have it.
  def title(text)
    text.to_s.delete(".").split.join(" ").sub(/\A(?:The )?Hon\b/, "The Hon")
  end

  # The rows of the "Electoral History" section: dates, then district, house, party and the reason it ended.
  def stints(document)
    rows = document.css(".electoral-history .detail-row").map do |row|
      district, house, party, reason = row.css(".detail-value > div").map { |div| text(div) }
      from, to = text(row.at_css(".detail-label")).split(/\s*-\s*/, 2)
      # The pages write "Unknown" for a party they don't know, which members.csv leaves blank.
      Stint.new(chamber: house.to_s, electorate: district.to_s, party: party == "Unknown" ? "" : party.to_s,
                entered: date(from), left: date(to),
                reason: reason.to_s)
    end
    markers, stints = rows.partition { |stint| stint.chamber.empty? }
    markers.each { |marker| give_reason(stints, marker) }
    stints.reject { |stint| stint.entered.nil? && stints.any? { |other| other.entered && other.left == stint.left } }
  end

  # A marker row's district is the reason the period that ended as it starts ended, when that period has none.
  def give_reason(stints, marker)
    ended = stints.find { |stint| stint.left && stint.left == marker.entered }
    ended.reason = marker.electorate if ended && ended.reason.empty?
  end

  # A date as the pages write it, such as "06 Mar 1959". "Current" and anything else unreadable is nil.
  def date(text)
    Date.strptime(text.to_s.strip, "%d %b %Y")
  rescue Date::Error
    nil
  end

  def text(node)
    node ? node.text.gsub(/[[:space:]]+/, " ").strip : ""
  end

  def cached(name)
    file = File.join(@cache_dir, name)
    return File.read(file, encoding: Encoding::UTF_8) if File.exist?(file)

    body = yield
    FileUtils.mkdir_p(@cache_dir)
    File.write("#{file}.tmp", body)
    File.rename("#{file}.tmp", file)
    body
  end

  def get(url)
    request(URI(url)) { |uri| Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT) }
  end

  def post(url, body)
    request(URI(url)) do |uri|
      Net::HTTP::Post.new(uri, "User-Agent" => USER_AGENT, "Content-Type" => "application/json").tap do |post|
        post.body = JSON.generate(body)
      end
    end
  end

  def request(uri)
    @sleeper.call(@delay) if @delay.positive?
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 120) do |http|
      http.request(yield(uri))
    end
    raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    String.new(response.body, encoding: Encoding::UTF_8)
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, IOError => e
    raise Error, "#{uri}: #{e.message}"
  end
end
