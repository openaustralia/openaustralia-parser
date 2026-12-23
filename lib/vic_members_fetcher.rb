# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require "json"
require "logger"
require "net/http"
require "nokogiri"
require "uri"

# Builds the Victorian members files, data/vic/people.csv and data/vic/members.csv, from the Parliament of Victoria's
# own members list and each member's page on its website.
#
# The Parliament's Hansard links every speaker to /members/<number>. The same number names the member's photo in its
# members list, so it is the key, as the NSW id is for data/nsw. A member with no photo has no number to be found, so
# they are listed in review.csv instead; they are all former members.
#
# The members list (/api/search/members) answers at most 100 people a request, and its pages repeat and skip people,
# so it is asked for one electorate at a time, every one of which has fewer, and then once more page by page, to
# catch anyone with no electorate.
#
# A former member's page lists each electorate they held, with its house and dates, and one party, with no dates,
# which goes on each of their rows. A current member's page gives each electorate and each party with its dates, so
# their rows split where either changes, but names the house of only their current electorate. The house of any other
# comes from the former members' pages, which name the house of every electorate they list.
class VicMembersFetcher
  class Error < StandardError; end

  BASE_URL = "https://www.parliament.vic.gov.au"
  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"
  PAGE_SIZE = 100
  ID_OFFSET = 4_000_000

  CHAMBERS = { "la" => "Legislative Assembly", "lc" => "Legislative Council",
               "10" => "Legislative Assembly", "20" => "Legislative Council" }.freeze

  TITLES = ["The Hon", "Hon", "Mr", "Mrs", "Ms", "Miss", "Dr", "Prof", "Sir", "Dame"].freeze

  # The titles at the start of a name, such as "The Hon. Dr." in "The Hon. Dr. Denis Napthine".
  TITLE_PREFIX = /\A(?:(?:#{TITLES.map { |t| Regexp.escape(t) }.join('|')})\.?\s+)+/

  # Words that start a last name, such as "de" in "Gabrielle de Vietri".
  PARTICLES = %w[de del della di da du la le van von].freeze

  Stint = Struct.new(:chamber, :electorate, :party, :entered, :left, keyword_init: true)
  Period = Struct.new(:name, :from, :to)
  Person = Struct.new(:id, :title, :first_name, :last_name, :url, :stints, keyword_init: true)

  # cache_dir: where each member's page is kept once fetched, so a second run reads it from there.
  def initialize(cache_dir:, delay: 0.5, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
    @cache_dir = cache_dir
    @delay = delay
    @logger = logger
    @sleeper = sleeper
  end

  # Returns the people with a number, and the entries that need a person to check them, each a hash with a name, an
  # address and a reason.
  def fetch
    found = []
    review = []
    listing.each_value do |entry|
      id = entry.dig("image", "src").to_s[%r{member-photo/(\d+)\.}, 1]
      if id.nil?
        review << { name: entry["title"], url: BASE_URL + entry["url"], reason: "no member number (the list has no photo)" }
        next
      end
      found << person(id.to_i, entry)
    end
    houses = electorate_houses(found)
    people = found.select do |person|
      reason = problem(person, houses)
      review << { name: "#{person.first_name} #{person.last_name}", url: person.url, reason: reason } if reason
      reason.nil?
    end
    [people.sort_by(&:id), review]
  end

  # The address of each numbered member's profile page, by their number.
  def profiles
    listing.each_value.filter_map do |entry|
      id = entry.dig("image", "src").to_s[%r{member-photo/(\d+)\.}, 1]
      [id.to_i, entry["url"]] if id
    end.to_h
  end

  # The address of the photo a member's profile page shows, larger than the members list's, or nil if it has none.
  # refresh: fetch the profile page again even if it's saved.
  def profile_photo(id, profile, refresh: false)
    image = Nokogiri::HTML(cached_page(id, profile, refresh: refresh)).at_css("meta[property='og:image']")&.[]("content")
    URI(image).path if image&.include?("member-photo/")
  end

  # A photo's bytes.
  def photo(path)
    get(path).b
  end

  # Writes people.csv, members.csv and review.csv into a folder.
  def self.write(directory, people, review)
    FileUtils.mkdir_p(directory)
    CSV.open(File.join(directory, "people.csv"), "w") do |csv|
      csv << ["vic id", "title", "first name", "last name"]
      people.each { |p| csv << [p.id, p.title, p.first_name, p.last_name] }
    end
    CSV.open(File.join(directory, "members.csv"), "w") do |csv|
      csv << ["member id", "vic id", "name", "chamber", "electorate", "party", "date of election", "type of election",
              "date ceased to be a member", "reason"]
      people.each { |p| member_rows(p).each { |row| csv << row } }
    end
    CSV.open(File.join(directory, "review.csv"), "w") do |csv|
      csv << %w[name url reason]
      review.each { |r| csv << [r[:name], r[:url], r[:reason]] }
    end
  end

  # One members.csv row for each period, with member ids as data/vic's README describes them: 1 for a first period in
  # the Assembly, 2 for a first in the Council, and 3 to 9 for the rest.
  def self.member_rows(person)
    used = { "Legislative Assembly" => false, "Legislative Council" => false }
    later = 3
    person.stints.sort_by { |s| s.entered || Date.new(9999) }.map do |stint|
      digit = if used[stint.chamber]
                (later += 1) - 1
              else
                used[stint.chamber] = true
                stint.chamber == "Legislative Assembly" ? 1 : 2
              end
      [ID_OFFSET + (person.id * 10) + digit, person.id, "#{person.first_name} #{person.last_name}".strip, stint.chamber,
       stint.electorate, stint.party, format_date(stint.entered), "", format_date(stint.left), ""]
    end
  end

  def self.format_date(date)
    date ? "#{date.day}.#{date.month}.#{date.year}" : ""
  end

  private

  # Each electorate's house, from every period whose page named it. A name found in both houses is left out.
  def electorate_houses(people)
    people.flat_map(&:stints).select(&:chamber).group_by(&:electorate)
          .transform_values { |stints| stints.map(&:chamber).uniq }
          .select { |_, chambers| chambers.size == 1 }.transform_values(&:first)
  end

  # Fills in the house of each of a person's periods, and says why they need checking by hand, if they do.
  def problem(person, houses)
    return "the page lists no electorate or house" if person.stints.empty?
    return "more than nine periods, combine some by hand" if person.stints.size > 9

    person.stints.each { |stint| stint.chamber ||= houses[stint.electorate] }
    end_before_next(person)
    unknown = person.stints.reject(&:chamber).map(&:electorate).uniq
    "no house found for #{unknown.join(', ')}" if unknown.any?
  end

  # Everyone in the members list, by its own id.
  def listing
    entries = {}
    electorates.each do |electorate|
      result = search("member-electorate" => electorate)
      raise Error, "#{electorate} has more than #{PAGE_SIZE} members" if result["totalMatching"] > PAGE_SIZE

      result["hits"].each { |hit| entries[hit["id"]] = hit }
    end
    page = 1
    loop do
      hits = search("page" => page)["hits"]
      hits.each { |hit| entries[hit["id"]] ||= hit }
      break if hits.size < PAGE_SIZE

      page += 1
    end
    @logger.info "#{entries.size} people in the members list"
    entries
  end

  def electorates
    filter = search({})["filters"].find { |f| f["name"] == "member-electorate" }
    raise Error, "The members list has no electorate filter" unless filter

    filter["items"].map { |item| item["id"] }
  end

  def search(params)
    query = URI.encode_www_form({ "page" => 1, "pageSize" => PAGE_SIZE }.merge(params))
    JSON.parse(get("/api/search/members?#{query}"))["result"]
  end

  def person(id, entry)
    html = cached_page(id, entry["url"])
    document = Nokogiri::HTML(html)
    title, first, last = split_name(text(document.at_css("main h1")).sub(/\s*\([^)]*\)\s*\z/, ""))
    party = party(document)
    stints = former_stints(document, party)
    stints = current_stints(document, entry, party) if stints.empty?
    Person.new(id: id, title: title, first_name: first, last_name: last, url: BASE_URL + entry["url"], stints: stints)
  end

  # The electorates a former member's page lists, each with its house, which the icon beside it names, and dates.
  def former_stints(document, party)
    document.css("main p").filter_map do |p|
      house = p.at_css("icon[name='la'], icon[name='lc']")&.[]("name")
      next unless house && p.at_css("strong")

      dates = text(p).match(/\((?<from>\d{1,2} \w+ \d{4})\s*-\s*(?<to>\d{1,2} \w+ \d{4})?\s*\)/)
      next unless dates

      Stint.new(chamber: CHAMBERS.fetch(house), electorate: text(p.at_css("strong")), party: party,
                entered: Date.parse(dates[:from]), left: dates[:to] && Date.parse(dates[:to]))
    end
  end

  # A current member's electorate, house and party, as the top of their page gives them.
  def current_stint(document, entry, party)
    header = document.at_css("main h1")&.parent
    return nil unless header

    house = header.at_css("a[href*='member-house=']")&.[]("href").to_s[/member-house=(\d+)/, 1] || entry["house"].to_s
    return nil unless CHAMBERS.key?(house)

    electorate = header.css("span.flex").map { |span| text(span) }.find { |t| t != "" && !span_link?(header, t) }
    Stint.new(chamber: CHAMBERS[house], electorate: electorate.to_s, party: party, entered: nil, left: nil)
  end

  # The pages often end a period on the day the next starts, and a few overlap, so each period ends the day before the
  # next one starts, as no one can be a member twice on one day.
  def end_before_next(person)
    person.stints = person.stints.sort_by { |stint| [stint.entered || Date.new(9999), stint.left || Date.new(9999)] }
    emptied = []
    person.stints.each_cons(2) do |earlier, later|
      next unless later.entered && (earlier.left.nil? || earlier.left >= later.entered)

      earlier.left = later.entered - 1
      emptied << earlier if earlier.entered && earlier.left < earlier.entered
    end
    # A period that started the day the next one did has no days left.
    person.stints -= emptied
  end

  # A current member's periods, from the dated electorates and parties on their page, split where either changes. Only
  # their current electorate's house is known here; the others are filled in later.
  def current_stints(document, entry, party)
    current = current_stint(document, entry, party)
    return [current].compact unless current

    electorates = dated_items(document, "electorate-represented-revealer")
    return [current] if electorates.empty?

    parties = dated_items(document, "party-represented-revealer")
    electorates.sort_by(&:from).flat_map do |seat|
      chamber = seat.name == current.electorate ? current.chamber : nil
      party_spans(seat, parties, current.party).map do |name, from, to|
        Stint.new(chamber: chamber, electorate: seat.name, party: name, entered: from, left: to)
      end
    end
  end

  # The parties during a seat's period, each with the part of the period it covers. The first starts with the period
  # and the last ends with it, so no day is lost to a gap between the page's dates.
  def party_spans(seat, parties, fallback)
    during = parties.select { |p| p.from <= (seat.to || Date::Infinity.new) && (p.to.nil? || p.to >= seat.from) }
                    .sort_by(&:from)
    return [[fallback, seat.from, seat.to]] if during.empty?

    during.each_with_index.map do |p, i|
      [p.name, i.zero? ? seat.from : [p.from, seat.from].max,
       i == during.size - 1 ? seat.to : [p.to, seat.to].compact.min]
    end
  end

  # The list a current member's page keeps in a show-more element's :items, such as
  # ["<strong>Hawthorn</strong> since 26 November 2022", "<strong>Hawthorn</strong> 29 November 2014 - 23 November 2018"].
  def dated_items(document, id)
    raw = document.at_css("##{id} show-more")&.[](":items")
    return [] unless raw

    JSON.parse(raw).filter_map do |item|
      fragment = Nokogiri::HTML.fragment(item)
      name = text(fragment.at_css("strong"))
      dates = text(fragment).delete_prefix(name).scan(/\d{1,2} [A-Z][a-z]+ \d{4}/).map { |d| Date.parse(d) }
      next if name.empty? || dates.empty?

      Period.new(name, dates[0], text(fragment).include?("since") ? nil : dates[1])
    end
  end

  def span_link?(header, text)
    header.css("span.flex a").any? { |a| text(a) == text }
  end

  # The party, from the link to it at the top of a current member's page or the "Party represented" section of a
  # former member's.
  def party(document)
    link = document.at_css("main a[href*='member-party=']")
    return text(link) if link

    heading = document.css("main h2").find { |h2| text(h2) == "Party represented" }
    text(heading&.parent&.at_css("p strong"))
  end

  # A name such as "Ms Gabrielle de Vietri" as its title, first name and last name. The last name is the last word,
  # with any "de" or "van" before it.
  def split_name(name)
    prefix = name[TITLE_PREFIX].to_s
    # Written "The Hon", as the NSW members files have it.
    title = prefix.delete(".").split.join(" ").sub(/\A(?:The )?Hon\b/, "The Hon")
    words = name.delete_prefix(prefix).split
    last = [words.pop]
    last.unshift(words.pop) while words.size > 1 && PARTICLES.include?(words.last.downcase)
    [title, words.join(" "), last.compact.join(" ")]
  end

  def text(node)
    node ? node.text.gsub(/[[:space:]]+/, " ").strip : ""
  end

  def cached_page(id, path, refresh: false)
    file = File.join(@cache_dir, "#{id}.html")
    return File.read(file) if !refresh && File.exist?(file)

    body = get(path)
    FileUtils.mkdir_p(@cache_dir)
    File.write("#{file}.tmp", body)
    File.rename("#{file}.tmp", file)
    body
  end

  def get(path, redirects = 3)
    @sleeper.call(@delay) if @delay.positive?
    uri = URI(path.start_with?("http") ? path : BASE_URL + path)
    @logger.info "Fetching #{uri}"
    response = request(uri)
    return get(URI.join(uri, response["location"]).to_s, redirects - 1) if response.is_a?(Net::HTTPRedirection) && redirects.positive?

    raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    String.new(response.body, encoding: Encoding::UTF_8)
  end

  def request(uri)
    @http ||= Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 120)
    @http.request(Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT))
  rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, IOError => e
    @http = nil
    raise Error, "#{uri}: #{e.message}"
  end
end
