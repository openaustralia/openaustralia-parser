#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/vic_members_fetcher"

# Builds data/vic/people.csv and members.csv from the Parliament of Victoria's members list and member pages. It writes
# into a folder of its own, so the result can be compared with the hand-kept files before anything is copied over.
class FetchVicMembers
  def initialize(args)
    @args = args
  end

  def run
    options = { delay: 0.5, cache_dir: "tmp/vic-members" }
    OptionParser.new do |opts|
      opts.banner = "Usage: fetch-vic-members.rb [options] [output-dir] (default tmp/vic-data)"
      opts.on("--cache-dir=PATH", "Keep fetched member pages here (default tmp/vic-members)") do |path|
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
    output_dir = @args.fetch(0, "tmp/vic-data")

    people, review = VicMembersFetcher.new(cache_dir: options[:cache_dir], delay: options[:delay]).fetch
    VicMembersFetcher.write(output_dir, people, review)
    puts "Wrote #{people.size} people to #{output_dir}, and #{review.size} to check by hand in review.csv"
  end
end

Configuration.report_errors { FetchVicMembers.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
