#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

require "csv"
require "optparse"

require_relative "lib/nt_members_builder"

# Builds data/nt/people.csv, members.csv and review.csv from the Legislative Assembly of the Northern Territory's
# members workbook, "Members First to Fifteenth Assemblies (1974 to Current)" on
# https://parliament.nt.gov.au/members/previous-assemblies. The Parliament's website answers scripts with a Cloudflare
# challenge, so the workbook has to be downloaded by hand; see docs/nt-assembly-documents.md.
class BuildNtMembers
  def initialize(args)
    @args = args
  end

  def run
    output = "data/nt"
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: build-nt-members.rb [--output-dir=PATH] <members-workbook.xlsx>"
      opts.on("--output-dir=PATH", "Write people.csv, members.csv and review.csv into PATH (default data/nt)") do |path|
        output = path
      end
    end
    workbook = parser.parse(@args).first
    abort parser.banner unless workbook

    existing_file = File.join(output, "people.csv")
    existing = File.exist?(existing_file) ? CSV.read(existing_file, headers: true).map(&:to_h) : []
    builder = NtMembersBuilder.new(NtMembersSpreadsheet.new(workbook), existing_people: existing)
    people = builder.people
    NtMembersBuilder.write(output, people, builder.review)
    puts "#{people.size} people, #{people.sum { |p| p.periods.size }} periods, #{builder.review.size} to review, in #{output}"
  end
end

BuildNtMembers.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
