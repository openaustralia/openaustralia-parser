#!/usr/bin/env ruby
# frozen_string_literal: true

require "csv"
require "optparse"

# Lists people who appear in both data/people.csv (federal) and data/nsw/people.csv, so someone who sat in both can be
# linked in data/person-links.csv. Reads the files only.
class NswFederalDuplicates
  HONORIFICS = %w[the hon mr mrs ms miss dr prof professor senator sir dame ac ao am oam mp mlc mla rev].freeze
  Match = Struct.new(:kind, :nsw_id, :nsw_name, :federal_id, :federal_name, :linked, :nsw_service, :federal_service, keyword_init: true)

  def self.parse_args(args)
    options = { data_dir: File.join(__dir__, "data"), kinds: ["full name", "middle name"], all: false }
    OptionParser.new do |opts|
      opts.banner = "Usage: find-nsw-federal-duplicates.rb [options]"
      opts.on("--data-dir=PATH", "Folder holding people.csv, nsw/ and person-links.csv (default data)") { |path| options[:data_dir] = path }
      opts.on("--surnames", "Also list people with the same surname and first initial") { options[:kinds] << "surname only" }
      opts.on("--linked", "Also list pairs already in person-links.csv") { options[:all] = true }
    end.parse!(args)
    options
  end

  def initialize(data_dir:, kinds: ["full name", "middle name"], all: false)
    @data_dir = data_dir
    @kinds = kinds
    @all = all
  end

  def report
    found = matches.select { |m| @kinds.include?(m.kind) }
    found = found.reject(&:linked) unless @all
    if found.empty?
      puts "No unlinked duplicates found"
      return
    end

    found.group_by(&:kind).each do |kind, group|
      puts "#{kind} (#{group.size})"
      group.each do |m|
        puts "  nsw #{m.nsw_id} #{m.nsw_name} (#{m.nsw_service})"
        puts "    federal person #{m.federal_id} #{m.federal_name} (#{m.federal_service || 'no federal service listed'})#{' [linked]' if m.linked}"
      end
    end
  end

  # Matches of three kinds, strongest first:
  #   full name:    the same first and last name, or the NSW name equals the federal alternative name
  #   middle name:  the same first and last name once the federal middle names are ignored
  #   surname only: the same last name and the same first initial, which needs a person's judgement
  def matches
    nsw_people.flat_map { |nsw| matches_for(nsw) }.uniq.sort_by { |m| [kind_rank(m.kind), m.nsw_name, m.federal_id] }
  end

  private

  def matches_for(nsw)
    federal_people.filter_map do |federal|
      kind = kind_of(nsw[:tokens], federal)
      next unless kind

      Match.new(kind: kind, nsw_id: nsw[:id], nsw_name: nsw[:name], federal_id: federal[:id], federal_name: federal[:name],
                linked: linked.include?([federal[:id], nsw[:id]]), nsw_service: nsw_years[nsw[:id]],
                federal_service: federal_service(federal))
    end
  end

  # The strongest match over every name the person has, so an alternate name is not hidden by a weaker match on the first.
  def kind_of(nsw_tokens, federal)
    return "full name" if federal[:names].any? { |tokens| tokens == nsw_tokens }
    return nil if nsw_tokens.size < 2

    first = nsw_tokens.first
    last = nsw_tokens.last
    candidates = federal[:names].select { |tokens| tokens.size >= 2 && tokens.last == last }
    return "middle name" if candidates.any? { |tokens| tokens.first == first }

    "surname only" if candidates.any? { |tokens| tokens.first[0] == first[0] }
  end

  def kind_rank(kind)
    ["full name", "middle name", "surname only"].index(kind)
  end

  def tokens(name)
    name.to_s.downcase.gsub(/[^[:alpha:]\s'-]/, " ").split.reject { |word| HONORIFICS.include?(word) }
  end

  def nsw_people
    @nsw_people ||= read("nsw/people.csv").filter_map do |row|
      name = [row["first name"], row["last name"]].compact.join(" ").strip
      next if name.empty?

      { id: row["nsw id"].to_i, name: name, tokens: tokens(name) }
    end
  end

  def federal_people
    @federal_people ||= read("people.csv").filter_map do |row|
      next if row["name"].to_s.strip.empty?

      names = [row["name"], *row.fields[4..]].compact.map { |name| tokens(name) }.reject(&:empty?)
      { id: 10_000 + row["person count"].to_i, name: row["name"], names: names }
    end
  end

  # Pairs already in person-links.csv, as [federal person id, nsw id].
  def linked
    @linked ||= read("person-links.csv").select { |row| row["state"] == "NSW" }
                                        .map { |row| [row["person id"].to_i, row["state id"].to_i] }
  end

  # The first and last years each NSW person sat, by chamber, so a match can be judged against federal service.
  def nsw_years
    @nsw_years ||= read("nsw/members.csv").group_by { |row| row["nsw id"].to_i }.transform_values do |rows|
      rows.group_by { |row| row["chamber"].to_s.sub("Legislative ", "") }.map do |chamber, stints|
        "#{chamber} #{span(stints, 'date of election', 'date ceased to be a member')}"
      end.join(", ")
    end
  end

  # Federal service for a person, found by name as the two files leave person count blank.
  def federal_service(federal)
    federal[:names].filter_map { |tokens| federal_years[tokens.join(" ")] }.first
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

NswFederalDuplicates.new(**NswFederalDuplicates.parse_args(ARGV)).report if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
