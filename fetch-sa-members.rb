#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/sa_members_fetcher"

# Builds data/sa/people.csv and members.csv from the Parliament of South Australia's members list and member pages. It
# writes into a folder of its own, so the result can be compared with any earlier files before anything is copied
# over.
class FetchSaMembers
  def initialize(args)
    @args = args
  end

  def run
    options = { delay: 0.5, cache_dir: "tmp/sa-members" }
    OptionParser.new do |opts|
      opts.banner = "Usage: fetch-sa-members.rb [options] [output-dir] (default tmp/sa-data)"
      opts.on("--cache-dir=PATH", "Keep fetched members list and pages here (default tmp/sa-members)") do |path|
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
    output_dir = @args.fetch(0, "tmp/sa-data")

    people, review = SaMembersFetcher.new(cache_dir: options[:cache_dir], delay: options[:delay]).fetch
    SaMembersFetcher.write(output_dir, people, review)
    puts "Wrote #{people.size} people to #{output_dir}, and #{review.size} to check by hand in review.csv"
  end
end

Configuration.report_errors { FetchSaMembers.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
