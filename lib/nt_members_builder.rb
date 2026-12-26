# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require_relative "nt_members_spreadsheet"

# Builds the Northern Territory members files, data/nt/people.csv and data/nt/members.csv, from the Legislative
# Assembly's members workbook (NtMembersSpreadsheet).
#
# The workbook gives no one an id, so people are matched across Assemblies by last name and first initial, and
# numbered in the order they first appear. An existing people.csv keeps everyone's number.
class NtMembersBuilder
  ID_OFFSET = 6_000_000
  CHAMBER = "Legislative Assembly"

  # The workbook's party key, with Labor spelt as the party spells it.
  PARTIES = {
    "ALP" => "Australian Labor Party",
    "CLP" => "Country Liberal Party",
    "IND" => "Independent",
    "NAT" => "National Party",
    "NTG" => "NT Greens",
    "TA" => "Territory Alliance"
  }.freeze

  # Two words make some last names.
  NAME_PARTICLES = %w[Ah].freeze

  Period = Struct.new(:division, :party, :entered, :left, :reason, :remarks, keyword_init: true)
  Person = Struct.new(:id, :key, :first_name, :last_name, :full_names, :periods, keyword_init: true)

  attr_reader :review

  def initialize(spreadsheet, existing_people: [])
    @rows = spreadsheet.rows
    @assemblies = spreadsheet.assemblies
    @existing = existing_people
    @review = []
  end

  def people
    people = {}
    @rows.each { |row| add(people, row) }
    people.each_value { |person| tidy(person) }
    check_divisions(people.values)
    check_reasons(people.values)
    number(people.values)
  end

  def self.write(directory, people, review)
    FileUtils.mkdir_p(directory)
    CSV.open(File.join(directory, "people.csv"), "w") do |csv|
      # twfy needs a title column. The workbook gives no titles.
      csv << ["nt id", "title", "first name", "last name"]
      people.each { |p| csv << [p.id, "", p.first_name, p.last_name] }
    end
    CSV.open(File.join(directory, "members.csv"), "w") do |csv|
      csv << ["member id", "nt id", "name", "chamber", "electorate", "party", "date of election", "type of election",
              "date ceased to be a member", "reason"]
      people.each { |p| member_rows(p).each { |row| csv << row } }
    end
    CSV.open(File.join(directory, "review.csv"), "w") do |csv|
      csv << %w[name reason]
      review.each { |r| csv << [r[:name], r[:reason]] }
    end
  end

  # Member ids end in 1 for a first period and 3 to 9 for the rest, as in data/sa.
  def self.member_rows(person)
    person.periods.each_with_index.map do |period, i|
      digit = i.zero? ? 1 : i + 2
      entered = i.positive? && person.periods[i - 1].reason == "changed_party" ? "changed_party" : ""
      [ID_OFFSET + (person.id * 10) + digit, person.id, "#{person.first_name} #{person.last_name}", CHAMBER,
       period.division, period.party, format_date(period.entered), entered, format_date(period.left), period.reason.to_s]
    end
  end

  def self.format_date(date)
    date ? "#{date.day}.#{date.month}.#{date.year}" : ""
  end

  private

  def add(people, row)
    person = find(people, row.member)
    unless person
      person = Person.new(key: key(row.member), first_name: first_name(row.member), last_name: last_name(row.member),
                          full_names: [], periods: [])
      people[person.key] = person
    end
    person.full_names << row.member
    entered = NtMembersSpreadsheet.date(row.from)
    left = NtMembersSpreadsheet.date(row.to)
    return flag(row, "no date it started (#{row.from.inspect})") unless entered
    return flag(row, "it ended (#{left}) before it started (#{entered})") if left && left < entered

    parties = row.party.split(%r{\s*/\s*|\s+}).reject(&:empty?)
    unknown = parties - PARTIES.keys
    return flag(row, "a party the workbook's key doesn't list (#{row.party})") if unknown.any?

    flag(row, "the party changed (#{row.party}), see the remarks: #{row.remarks}") if parties.uniq.size > 1
    person.periods << Period.new(division: division(row.division), party: PARTIES.fetch(parties.first),
                                 entered: entered, left: left, remarks: row.remarks)
  end

  # "Mulka - (Name change from Nhulunbuy)" is Mulka.
  def division(text)
    text.sub(/\s*\(.*\)\z/, "").sub(/\s*[-–]\z/, "")
  end

  def flag(row, reason)
    @review << { name: row.member, reason: "#{ordinal(row.assembly)} Assembly: #{reason}" }
    nil
  end

  def key(name)
    "#{last_name(name).downcase}|#{given_names(name).first.to_s[0]&.downcase}"
  end

  # The same last name, and first names with the same initial ("Terrance" and "Terence"), or one's name in brackets
  # the other's first name ("William (Bill) Carl Yan" and "Bill Yan").
  def find(people, name)
    people.each_value.find do |person|
      person.last_name.casecmp?(last_name(name)) && person.full_names.any? { |other| same_person?(other, name) }
    end
  end

  def same_person?(one, other)
    return true if given_names(one).first.to_s[0]&.casecmp?(given_names(other).first.to_s[0].to_s)

    [[one, other], [other, one]].any? { |a, b| a[/\(([^)]+)\)/, 1]&.casecmp?(given_names(b).first.to_s) }
  end

  # Without nicknames in brackets: "Robert Lindsay (Bob) Collins" is Robert Lindsay.
  def given_names(name)
    words = name.gsub(/\([^)]*\)/, " ").split
    words.take(words.size - last_name(name).split.size)
  end

  def last_name(name)
    words = name.gsub(/\([^)]*\)/, " ").split
    return words.last.to_s if words.size < 3 || !NAME_PARTICLES.include?(words[-2])

    words.last(2).join(" ")
  end

  # The name people use: the one in brackets, if any, otherwise the first.
  def first_name(name)
    name[/\(([^)]+)\)/, 1] || given_names(name).first.to_s
  end

  def tidy(person)
    check_names(person)
    periods = person.periods.sort_by(&:entered)
    # No one can be a member twice on one day.
    periods.each_cons(2) { |earlier, later| earlier.left = later.entered - 1 if earlier.left.nil? || earlier.left >= later.entered }
    person.periods = merge(periods)
    person.periods.each_with_index { |period, i| period.reason = reason(period, person.periods[i + 1]) }
    @review << { name: person.full_names.first, reason: "more than nine periods, combine some by hand" } if person.periods.size > 9
  end

  def check_names(person)
    names = person.full_names.uniq
    return if names.combination(2).all? { |one, other| same_person?(one, other) }

    @review << { name: names.first, reason: "one person, or several? #{names.join('; ')}" }
  end

  # An Assembly's period runs into the next one's when the member held the same division for the same party.
  def merge(periods)
    periods.each_with_object([]) do |period, merged|
      last = merged.last
      if last && last.division == period.division && last.party == period.party && last.left &&
         same_election?(last.left, period.entered)
        last.left = period.left
        last.remarks = [last.remarks, period.remarks].join(" ").strip
      else
        merged << period
      end
    end
  end

  # A period ends at a general election when it ends the day before, on or the day after an Assembly's last day.
  def at_election?(day)
    @assemblies.any? { |a| a.until && (a.until - day).abs <= 1 }
  end

  # One Assembly ends on left and the next is elected on entered, so the member sat through the election.
  def same_election?(left, entered)
    @assemblies.any? do |a|
      following = @assemblies.find { |b| b.number == a.number + 1 }
      a.until && following&.elected && (a.until - left).abs <= 1 && (following.elected - entered).abs <= 1
    end
  end

  # Why a period ended, as twfy codes it, from the remarks of the Assembly it ended in.
  def reason(period, following)
    return nil unless period.left
    return "died" if period.remarks.match?(/Deceased|Passed away|\bDied\b/i)
    return "resigned" if period.remarks.match?(/\bResigned\b(?! as (?!(?:a|the) member)| from | ALP| TA| CLP)/i)

    if at_election?(period.left)
      return "retired" if period.remarks.match?(/\bRetired\b/i)
      return "general_election_standing" if period.remarks.match?(/\bDefeated\b/i)

      return "general_election"
    end
    return "changed_party" if following && following.entered == period.left + 1 && following.party != period.party
    return "retired" if period.remarks.match?(/\bRetired\b/i)

    nil
  end

  # Two people can't hold one division on the same day, so one of their dates is wrong.
  def check_divisions(people)
    periods = people.flat_map { |person| person.periods.map { |period| [person, period] } }
    periods.group_by { |_, period| period.division }.each_value do |held|
      held.combination(2) do |(a, first), (b, second)|
        # The last Assembly's rows end on election day, as the next one's start.
        next if a.equal?(b) || (first.left && first.left <= second.entered) || (second.left && second.left <= first.entered)

        @review << { name: a.full_names.last, reason: "holds #{first.division} on the same days as #{b.full_names.last}" }
      end
    end
  end

  def check_reasons(people)
    people.each do |person|
      person.periods.each do |period|
        next unless period.left && period.reason.nil?

        @review << { name: person.full_names.last, reason: "left on #{period.left} with no reason given" }
      end
    end
  end

  def number(people)
    # Matched on the names as saved, as a nickname changes the key's initial.
    ids = @existing.to_h { |row| [saved_name(row["first name"], row["last name"]), row["nt id"].to_i] }
    next_id = (ids.values.max || 0) + 1
    people.each do |person|
      person.id = ids[saved_name(person.first_name, person.last_name)]
      unless person.id
        person.id = next_id
        next_id += 1
      end
    end
    people.sort_by(&:id)
  end

  def saved_name(first, last)
    "#{last.to_s.downcase}|#{first.to_s.downcase}"
  end

  def ordinal(number)
    suffix = (11..13).cover?(number % 100) ? "th" : { 1 => "st", 2 => "nd", 3 => "rd" }.fetch(number % 10, "th")
    "#{number}#{suffix}"
  end
end
