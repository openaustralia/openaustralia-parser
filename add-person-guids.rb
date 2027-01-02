#!/usr/bin/env ruby
# frozen_string_literal: true

require "csv"
require "optparse"
require "securerandom"

require_relative "lib/person_guids"
require_relative "find-state-duplicates"

# Gives everyone in the federal and state people.csv files a permanent id in data/person-guids.csv. People linked in
# data/person-links.csv share one. When a new link joins two people who each have an id, the person they are linked to
# keeps theirs, and data/person-guid-redirects.csv records the other. Changes those two files only.
class AddPersonGuids
  PREFIX = "au.org.openaustralia.person."

  # guid is nil for someone who has none yet. person_id is the one the site uses, which linked people share.
  Row = Struct.new(:guid, :parliament, :id, :name, :person_id, :own_person_id, keyword_init: true) do
    def key = [parliament, id]
    def to_s = "#{parliament} #{id} #{name}"
  end

  def self.run(args)
    data_dir = File.join(__dir__, "data")
    OptionParser.new do |opts|
      opts.banner = "Usage: add-person-guids.rb [--data-dir=PATH]"
      opts.on("--data-dir=PATH", "Folder holding people.csv, the state folders and person-links.csv (default data)") { |path| data_dir = path }
    end.parse!(args)
    new(data_dir).run
  end

  def initialize(data_dir)
    @data_dir = data_dir
    @guids = PersonGuids.new(data_dir)
    @redirects = @guids.redirects.dup
  end

  def run
    check_everyone_is_still_listed
    check_no_id_is_shared
    added = rows.count { |row| row.guid.nil? }
    already_replaced = @redirects.size
    rows.group_by(&:person_id).each_value { |same_person| share_guid(same_person) }

    write(PersonGuids::FILE, %w[guid parliament id name], rows.map { |row| [row.guid, row.parliament, row.id, row.name] })
    write(PersonGuids::REDIRECTS_FILE, ["old guid", "new guid"], @redirects.to_a)
    puts "Added #{added} rows and replaced #{@redirects.size - already_replaced} ids"
  end

  # Everyone in the people.csv files, in the order person-guids.csv lists them.
  def rows
    @rows ||= (federal_rows + StateDuplicates::ID_OFFSETS.keys.flat_map { |state| state_rows(state) })
  end

  private

  def share_guid(same_person)
    kept_first = same_person.partition { |row| row.person_id == row.own_person_id }.flatten(1)
    kept, *others = kept_first.filter_map(&:guid).uniq
    kept ||= "#{PREFIX}#{SecureRandom.uuid}"
    # Points earlier replacements at the id still in use, so nobody has to follow a chain.
    @redirects.transform_values! { |new_guid| others.include?(new_guid) ? kept : new_guid }
    others.each { |old| @redirects[old] = kept }
    same_person.each { |row| row.guid = kept }
  end

  def check_everyone_is_still_listed
    gone = @guids.guids.keys - rows.map(&:key)
    return if gone.empty?

    raise PersonGuids::Error, "#{PersonGuids::FILE} has people who are in no people.csv: #{gone.map { |key| key.join(' ') }.join(', ')}. " \
                              "If their id there changed, change it in #{PersonGuids::FILE} too."
  end

  # Taking a link out leaves two people with one id, and only a person can say who keeps it.
  def check_no_id_is_shared
    shared = rows.select(&:guid).group_by(&:guid).values.find { |same_guid| same_guid.map(&:person_id).uniq.size > 1 }
    return unless shared

    raise PersonGuids::Error, "#{shared.join(', ')} share #{shared.first.guid} but person-links.csv doesn't link them. " \
                              "See docs/data-updates.md for how to separate them."
  end

  def federal_rows
    read("people.csv").select { |row| row["person count"].to_s.match?(/\A\d+\z/) }.map do |row|
      row_for("federal", row["person count"].to_i, row["name"], 10_000)
    end.sort_by(&:id)
  end

  def state_rows(state)
    read("#{state}/people.csv").map do |row|
      row_for(state.upcase, row["#{state} id"].to_i, "#{row['first name']} #{row['last name']}".strip, StateDuplicates::ID_OFFSETS.fetch(state))
    end.sort_by(&:id)
  end

  def row_for(parliament, id, name, offset)
    Row.new(guid: @guids.guids[[parliament, id]], parliament: parliament, id: id, name: name,
            person_id: links.fetch([parliament, id], offset + id), own_person_id: offset + id)
  end

  # Each linked state person's person id, by [state, state id].
  def links
    @links ||= read("person-links.csv").to_h { |row| [[row["state"], row["state id"].to_i], row["person id"].to_i] }
  end

  def read(file)
    CSV.read(File.join(@data_dir, file), headers: true, encoding: "UTF-8")
  end

  def write(file, header, lines)
    File.write(File.join(@data_dir, file), [header, *lines].map(&:to_csv).join)
  end
end

AddPersonGuids.run(ARGV) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
