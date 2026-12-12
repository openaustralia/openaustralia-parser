# frozen_string_literal: true

require "csv"
require "json"
require "net/http"
require "uri"

require_relative "nsw_hansard_fetcher"

# Fills the blank names in data/nsw/people.csv, and the matching blank names in members.csv, from the NSW Parliament's
# Hansard "by speaker" search, which returns the member's name for a member id. Names already in the files are never
# changed, as they were checked by hand.
class NswMemberNames
  class Error < StandardError; end

  URL = "https://api.parliament.nsw.gov.au/api/hansard/search/byspeaker"

  # lookup: called with an nsw id, returns the API's member record or nil. Replaced in specs.
  def initialize(directory:, lookup: nil, delay: 0.5, sleeper: Kernel.method(:sleep))
    @directory = directory
    @lookup = lookup || method(:fetch)
    @delay = delay
    @sleeper = sleeper
  end

  # Returns the names filled, as { nsw_id => "Title First Last" }, and the ids the API has no name for.
  def fill(dry_run: false)
    people = CSV.read(people_path, headers: true)
    members = CSV.read(members_path, headers: true)
    filled = {}
    missing = []

    people.each do |row|
      next unless blank?(row["first name"]) && blank?(row["last name"])

      name = name_for(row["nsw id"])
      next missing << row["nsw id"] unless name

      row["title"], row["first name"], row["last name"] = name
      filled[row["nsw id"]] = name.compact.join(" ")
    end

    # From every named person, not only those named in this run, so a run that stopped between the two saves can be finished.
    members_changed = false
    members.each do |row|
      next unless blank?(row["name"])

      person = people.find { |p| p["nsw id"] == row["nsw id"] }
      next if person.nil? || (blank?(person["first name"]) && blank?(person["last name"]))

      row["name"] = "#{person['first name']} #{person['last name']}"
      members_changed = true
    end

    unless dry_run
      write(people_path, people) unless filled.empty?
      write(members_path, members) if members_changed
    end
    { filled: filled, missing: missing }
  end

  private

  def people_path = File.join(@directory, "people.csv")
  def members_path = File.join(@directory, "members.csv")

  def blank?(value) = value.nil? || value.strip.empty?

  # The preferred name, as Hansard prints it, and the title without its full stop, as the files write it.
  def name_for(nsw_id)
    member = @lookup.call(nsw_id)
    return nil unless member && !blank?(member["LastName"])

    first = blank?(member["Preferred"]) ? member["FirstName"].to_s.split.first : member["Preferred"]
    title = member["Title"].to_s.delete_suffix(".").strip
    [blank?(title) ? nil : title, first, member["LastName"].strip]
  end

  def fetch(nsw_id)
    @sleeper.call(@delay) if @delay.positive?
    uri = URI("#{URL}?memberId=#{Integer(nsw_id)}&rowLimit=1")
    response = Net::HTTP.get_response(uri, { "User-Agent" => NswHansardFetcher::USER_AGENT })
    raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)["data"]&.find { |member| member["Id"].to_s == nsw_id.to_s }
  end

  # Writes to a temporary name first, so an interrupted run never leaves a half-written file.
  def write(path, table)
    File.write("#{path}.tmp", table.to_csv)
    File.rename("#{path}.tmp", path)
  end
end
