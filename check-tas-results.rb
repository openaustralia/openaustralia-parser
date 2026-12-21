#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/tas_results_watch"

# Checks the Tasmanian Electoral Commission for election and recount results newer than data/tas. It exits 1 and lists
# them when there are any, so the daily run reports that the Tasmanian members need updating by hand.
class CheckTasResults
  def initialize(args)
    @args = args
  end

  def run
    Configuration.new
    Configuration.report_errors { check }
  end

  private

  def check
    options = { known: File.join(__dir__, "data/tas/tec-results.txt") }
    OptionParser.new do |opts|
      opts.banner = "Usage: check-tas-results.rb [options]"
      opts.on("--remember", "Record every result page found as used, after updating data/tas from them") { options[:remember] = true }
    end.parse!(@args)

    watch = TasResultsWatch.new(known: options[:known])
    if options[:remember]
      watch.remember
      puts "Recorded #{watch.results.size} result pages in #{options[:known]}"
      return
    end

    found = watch.new_results
    return if found.empty?

    puts "New Tasmanian election results to add to data/tas:", found
    exit 1
  end
end

CheckTasResults.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
