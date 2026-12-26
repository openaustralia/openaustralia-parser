#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/state_members_xml"
require_relative "find-state-duplicates"

# Writes each state's people, members and electorates as XML into <members_xml_path>/<state>/. It loads no database.
class ParseStateMembers
  def initialize(args)
    @args = args
  end

  def run
    options = { states: StateDuplicates::ID_OFFSETS.keys, data_dir: File.join(__dir__, "data") }
    OptionParser.new do |opts|
      opts.banner = "Usage: parse-state-members.rb [--state=STATE] [--output-dir=PATH] [--data-dir=PATH]"
      opts.on("--state=STATE", StateDuplicates::ID_OFFSETS.keys, "Write only this state (default every state)") { |state| options[:states] = [state] }
      opts.on("--output-dir=PATH", "Write to PATH/<state> instead of conf.members_xml_path/<state>") { |path| options[:output_dir] = path }
      opts.on("--data-dir=PATH", "Folder holding the state folders and person-links.csv (default data)") { |path| options[:data_dir] = path }
    end.parse!(@args)

    output_dir = options[:output_dir] || Configuration.new.members_xml_path
    options[:states].each do |state|
      directory = File.join(output_dir, state)
      xml = StateMembersXML.new(state: state, id_offset: StateDuplicates::ID_OFFSETS.fetch(state), data_dir: options[:data_dir])
      xml.write(directory)
      puts "#{state}: wrote #{xml.terms.size} terms to #{directory}/{people.xml,members.xml,divisions.xml}"
    end
  end
end

Configuration.report_errors { ParseStateMembers.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
