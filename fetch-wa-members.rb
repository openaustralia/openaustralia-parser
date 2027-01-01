#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/wa_members_fetcher"

# Builds data/wa/people.csv and members.csv from the Parliament of Western Australia's members list and member pages. It
# writes into a folder of its own, so the result can be compared with any earlier files before anything is copied
# over.
class FetchWaMembers
  def initialize(args)
    @args = args
  end

  def run
    Configuration.new
    Configuration.report_errors { fetch }
  end

  def fetch
    options = { delay: 0.5, cache_dir: "tmp/wa-members" }
    OptionParser.new do |opts|
      opts.banner = "Usage: fetch-wa-members.rb [options] [output-dir] (default tmp/wa-data)"
      opts.on("--cache-dir=PATH", "Keep fetched members list and pages here (default tmp/wa-members)") do |path|
        options[:cache_dir] = path
      end
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 0.5)") do |seconds|
        options[:delay] = seconds
      end
    end.parse!(@args)

    if @args.size > 1
      puts "Give at most one folder to write into"
      exit 1
    end
    output_dir = @args.fetch(0, "tmp/wa-data")

    people, review = WaMembersFetcher.new(cache_dir: options[:cache_dir], delay: options[:delay]).fetch
    WaMembersFetcher.write(output_dir, people, review)
    puts "Wrote #{people.size} people to #{output_dir}, and #{review.size} to check by hand in review.csv"
  end
end

FetchWaMembers.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
