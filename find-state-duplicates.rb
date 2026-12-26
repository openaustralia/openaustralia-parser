#!/usr/bin/env ruby
# frozen_string_literal: true

require "csv"
require "date"
require "optparse"

# Lists people in one state's files (data/<state>/people.csv) who also appear in data/people.csv (federal) or in
# another state's files, so someone who sat in both can be linked in data/person-links.csv, or recorded as a different
# person in data/person-not-links.csv, or set aside in data/person-unsure.csv while nobody can tell. A pair whose dates
# of birth are both known and differ is settled as different people. Reads the files only.
class StateDuplicates
  HONORIFICS = %w[the hon mr mrs ms miss dr prof professor senator sir dame ac ao am oam mp mlc mla rev].freeze
  # Each state's person ids start here, as twfy numbers them.
  ID_OFFSETS = { "nsw" => 3_000_000, "vic" => 4_000_000, "sa" => 5_000_000, "nt" => 6_000_000, "wa" => 8_000_000, "tas" => 9_000_000, "act" => 10_000_000 }.freeze

  Match = Struct.new(:kind, :state_id, :state_name, :other, :other_id, :person_id, :other_name, :linked, :different, :unsure,
                     :state_service, :other_service, :state_dob, :other_dob, keyword_init: true) do
    # Whether both dates of birth are known and differ, which settles the pair as different people.
    def born_apart?
      !state_dob.nil? && !other_dob.nil? && state_dob != other_dob
    end

    def settled?
      linked || different || unsure || born_apart?
    end
  end

  def self.parse_args(args)
    options = { data_dir: File.join(__dir__, "data"), states: ["nsw"], kinds: ["full name", "middle name"], all: false, check: false, summary: false }
    OptionParser.new do |opts|
      opts.banner = "Usage: find-state-duplicates.rb [options]"
      opts.on("--state=STATE", ID_OFFSETS.keys + ["all"], "The state to check, or all (default nsw)") do |state|
        options[:states] = state == "all" ? ID_OFFSETS.keys : [state]
      end
      opts.on("--data-dir=PATH", "Folder holding people.csv, the state folders and person-links.csv (default data)") { |path| options[:data_dir] = path }
      opts.on("--surnames", "Also list people with the same surname and first initial") { options[:kinds] << "surname only" }
      opts.on("--linked", "Also list pairs already in person-links.csv, person-not-links.csv or person-unsure.csv") { options[:all] = true }
      opts.on("--check", "Exit 1 if any pair is in none of those files") { options[:check] = true }
      opts.on("--summary", "Print only how many pairs are unchecked in each house") { options[:summary] = true }
    end.parse!(args)
    options
  end

  # state: the state whose people are checked, such as "vic".
  def initialize(data_dir:, state:, kinds: ["full name", "middle name"], all: false)
    @data_dir = data_dir
    @state = state
    @kinds = kinds
    @all = all
  end

  # Reports on every state given that has a people.csv, and with check, exits 1 if any pair is unchecked.
  def self.run(data_dir:, states:, check:, summary: false, **)
    found = states.select { |state| File.exist?(File.join(data_dir, state, "people.csv")) }
                  .sum { |state| new(data_dir: data_dir, state: state, **).then { |d| summary ? d.summary : d.report } }
    exit 1 if check && found.positive?
  end

  # Prints the pairs to check, and returns how many are unchecked, whether or not settled pairs are shown too.
  def report
    found = matches.select { |m| @kinds.include?(m.kind) }
    unchecked = found.count { |m| !m.settled? }
    found = found.reject(&:settled?) unless @all
    if found.empty?
      puts "#{@state}: no unchecked duplicates found"
      return 0
    end

    found.group_by(&:kind).each do |kind, group|
      puts "#{@state} #{kind} (#{group.size})"
      group.each do |m|
        puts "  #{@state} #{m.state_id} #{m.state_name} (#{m.state_service}#{born(m.state_dob)})"
        other = m.other == "federal" ? "federal person #{m.person_id}" : "#{m.other} #{m.other_id} (person #{m.person_id})"
        puts "    #{other} #{m.other_name} (#{m.other_service || "no #{m.other} service listed"}#{born(m.other_dob)})#{tags(m)}"
      end
    end
    unchecked
  end

  # Prints how many unchecked pairs each of the state's houses has, counting a pair under every house its member sat in,
  # and returns how many are unchecked.
  def summary
    unchecked = matches.select { |m| @kinds.include?(m.kind) }.reject(&:settled?)
    counts = unchecked.flat_map { |m| chambers(@state)[m.state_id] || ["no house listed"] }.tally
    puts "#{@state}: #{unchecked.size} unchecked"
    puts "::warning title=Possible duplicates::#{@state} has #{unchecked.size} unchecked name matches" if ENV["GITHUB_ACTIONS"] && unchecked.any?
    counts.sort.each { |house, count| puts "  #{house}: #{count}" }
    unchecked.size
  end

  # Matches of three kinds, strongest first:
  #   full name:    the same first and last name, or the state name equals the federal alternative name
  #   middle name:  the same first and last name once the other's middle names are ignored
  #   surname only: the same last name and the same first initial, which needs a person's judgement
  def matches
    state_people.flat_map { |person| matches_for(person) }.uniq
                .sort_by { |m| [kind_rank(m.kind), m.state_name, m.other, m.person_id] }
  end

  # The other parliaments in the data folder: federal, and each state with a people.csv but this one.
  def others
    ["federal"] + (ID_OFFSETS.keys - [@state]).select { |state| File.exist?(File.join(@data_dir, state, "people.csv")) }
  end

  private

  # " [linked]" and the like, for how a pair was settled.
  def tags(match)
    labels = { "linked" => match.linked, "different" => match.different, "unsure" => match.unsure }.select { |_, v| v }.keys
    labels << "born apart" if labels.empty? && match.born_apart?
    labels.map { |label| " [#{label}]" }.join
  end

  def born(dob)
    dob ? ", born #{dob.iso8601}" : ""
  end

  # A full date of birth, written yyyy-mm-dd, or nil for a blank, a year alone or anything else.
  def dob(text)
    Date.strptime(text.to_s.strip, "%Y-%m-%d") if text.to_s.strip.match?(/\A\d{4}-\d{1,2}-\d{1,2}\z/)
  rescue Date::Error
    nil
  end

  def matches_for(person)
    others.flat_map do |other|
      candidates(other).filter_map do |candidate|
        kind = kind_of(person[:tokens], candidate)
        next unless kind

        Match.new(kind: kind, state_id: person[:id], state_name: person[:name], other: other, other_id: candidate[:id],
                  person_id: candidate[:person_id], other_name: candidate[:name],
                  linked: person[:person_id] == candidate[:person_id],
                  different: listed?(not_links, person, other, candidate),
                  unsure: listed?(unsure, person, other, candidate),
                  state_service: service(@state)[person[:id]], other_service: candidate[:service],
                  state_dob: person[:dob], other_dob: candidate[:dob])
      end
    end
  end

  # The strongest match over every name the person has, so an alternate name is not hidden by a weaker match on the first.
  def kind_of(tokens, candidate)
    return "full name" if candidate[:names].any? { |names| names == tokens }
    return nil if tokens.size < 2

    first = tokens.first
    last = tokens.last
    same_last = candidate[:names].select { |names| names.size >= 2 && names.last == last }
    return "middle name" if same_last.any? { |names| names.first == first }

    "surname only" if same_last.any? { |names| names.first[0] == first[0] }
  end

  def kind_rank(kind)
    ["full name", "middle name", "surname only"].index(kind)
  end

  def tokens(name)
    name.to_s.downcase.gsub(/[^[:alpha:]\s'-]/, " ").split.reject { |word| HONORIFICS.include?(word) }
  end

  def state_people
    @state_people ||= people(@state)
  end

  def candidates(other)
    other == "federal" ? federal_people : people(other)
  end

  # A state's people, each with the person id twfy gives them, which person-links.csv can change.
  def people(state)
    @people ||= {}
    @people[state] ||= read("#{state}/people.csv").filter_map do |row|
      name = [row["first name"], row["last name"]].compact.join(" ").strip
      next if name.empty?

      id = row["#{state} id"].to_i
      { id: id, name: name, tokens: tokens(name), names: [tokens(name)], service: service(state)[id], dob: dob(row["dob"]),
        person_id: links[[state.upcase, id]] || (ID_OFFSETS.fetch(state) + id) }
    end
  end

  def federal_people
    @federal_people ||= read("people.csv").filter_map do |row|
      next if row["name"].to_s.strip.empty?

      names = [row["name"], *row.fields[4..]].compact.map { |name| tokens(name) }.reject(&:empty?)
      person_id = 10_000 + row["person count"].to_i
      { id: person_id, person_id: person_id, name: row["name"], names: names, service: federal_service(names),
        dob: dob(row["birthday"]) }
    end
  end

  # Each linked state person's person id, by [state, state id].
  def links
    @links ||= read("person-links.csv").to_h { |row| [[row["state"], row["state id"].to_i], row["person id"].to_i] }
  end

  # Whether a list of pairs holds these two, written from either side.
  def listed?(pairs, person, other, candidate)
    pairs.include?([@state.upcase, person[:id], candidate[:person_id]]) ||
      (other != "federal" && pairs.include?([other.upcase, candidate[:id], person[:person_id]]))
  end

  # Each pair checked and found to be different people, as [state, state id, the other's person id].
  def not_links
    @not_links ||= pairs("person-not-links.csv")
  end

  # Each pair checked without settling whether they are the same person, kept apart until someone can tell.
  def unsure
    @unsure ||= pairs("person-unsure.csv")
  end

  def pairs(file)
    read(file).to_set { |row| [row["state"], row["state id"].to_i, row["person id"].to_i] }
  end

  # The houses each person in a state sat in.
  def chambers(state)
    @chambers ||= {}
    @chambers[state] ||= stints(state).transform_values { |rows| rows.map { |row| row["chamber"] }.uniq.sort }
  end

  # Each person's rows in a state's members.csv, by state id.
  def stints(state)
    read("#{state}/members.csv").group_by { |row| row["#{state} id"].to_i }
  end

  # The first and last years each person in a state sat, by chamber, so a match can be judged against the other's.
  def service(state)
    @service ||= {}
    @service[state] ||= read("#{state}/members.csv").group_by { |row| row["#{state} id"].to_i }.transform_values do |rows|
      rows.group_by { |row| row["chamber"].to_s.sub("Legislative ", "") }.map do |chamber, stints|
        "#{chamber} #{span(stints, 'date of election', 'date ceased to be a member')}"
      end.join(", ")
    end
  end

  # Federal service for a person, found by name as the two files leave person count blank.
  def federal_service(names)
    names.filter_map { |tokens| federal_years[tokens.join(" ")] }.first
  end

  # The same for federal service, from representatives.csv and senators.csv, by name.
  def federal_years
    @federal_years ||= (read("representatives.csv").map { |r| ["House", r] } + read("senators.csv").map { |r| ["Senate", r] })
                       .group_by { |_house, row| tokens(row["name"]).join(" ") }.transform_values do |pairs|
      pairs.group_by(&:first).map do |house, rows|
        "#{house} #{span(rows.map(&:last), 'Date of election', 'Date ceased to be a Member')}"
      end.join(", ")
    end
  end

  # "1988-1995", with "now" when a stint has no end date.
  def span(rows, from, to)
    starts = rows.map { |row| year(row[from]) }.reject(&:empty?)
    ends = rows.map { |row| row[to].to_s.strip.empty? ? "now" : year(row[to]) }
    "#{starts.min}-#{ends.include?('now') ? 'now' : ends.max}"
  end

  # The year of a d.m.yyyy or dd/mm/yyyy date.
  def year(date)
    date.to_s.split(%r{[./]}).last.to_s
  end

  def read(file)
    CSV.read(File.join(@data_dir, file), headers: true, skip_blanks: true).reject { |row| row.fields.compact.empty? }
  end
end

StateDuplicates.run(**StateDuplicates.parse_args(ARGV)) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
