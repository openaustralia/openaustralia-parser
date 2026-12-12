#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "optparse"

require_relative "lib/nsw_member_names"

# Fills blank names in data/nsw/people.csv and members.csv from the NSW Parliament's Hansard API.
class FillNswNames
  def initialize(args)
    @options = { directory: File.join(__dir__, "data", "nsw"), dry_run: false }
    OptionParser.new do |opts|
      opts.banner = "Usage: fill-nsw-names.rb [options]"
      opts.on("--directory=PATH", "Folder holding people.csv and members.csv (default data/nsw)") { |path| @options[:directory] = path }
      opts.on("--dry-run", "Show the names found without changing the files") { @options[:dry_run] = true }
    end.parse!(args)
  end

  def run
    result = NswMemberNames.new(directory: @options[:directory]).fill(dry_run: @options[:dry_run])
    result[:filled].each { |id, name| puts "#{@options[:dry_run] ? 'Would fill' : 'Filled'} nsw id #{id}: #{name}" }
    puts "The API has no name for nsw id #{result[:missing].join(', ')}" unless result[:missing].empty?
    puts "No blank names to fill" if result[:filled].empty? && result[:missing].empty?
  end
end

FillNswNames.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
