#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "date"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/vic_hansard_fetcher"

# Saves Parliament of Victoria Hansard from the Parliament's website into <xml_path>/orig. It only fetches: nothing is
# loaded, and nothing is written to the database.
class FetchVic
  def initialize(args)
    @args = args
  end

  def parse_date(text)
    case text
    when "today" then Date.today
    when "yesterday" then Date.today - 1
    else Date.parse(text)
    end
  end

  def run
    options = { delay: 0.5 }

    OptionParser.new do |opts|
      opts.banner = <<~USAGE
        Usage: fetch-vic.rb [options] <from-date> [<to-date>]
            formatting of date:
              year-month-day or today or yesterday
      USAGE
      opts.on("--output-dir=PATH", "Save into PATH/orig instead of conf.xml_path/orig") do |path|
        options[:output_dir] = path
      end
      opts.on("--check", "Only list the days that are missing or changed since they were fetched; fetch nothing") do
        options[:check] = true
      end
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 0.5)") do |seconds|
        options[:delay] = seconds
      end
    end.parse!(@args)

    unless [1, 2].include?(@args.size)
      puts "Need to supply one or two dates"
      exit 1
    end

    from_date = parse_date(@args[0])
    to_date = @args.size == 1 ? from_date : parse_date(@args[1])
    output_dir = options[:output_dir] || Configuration.new.xml_path

    result = VicHansardFetcher.new(output_dir: output_dir, delay: options[:delay], check: options[:check]).fetch(from_date, to_date)
    if options[:check]
      puts "#{result[:missing]} chamber days missing from #{output_dir}/orig, #{result[:changed]} changed since they were fetched, " \
           "#{result[:skipped]} saved and current, #{result[:pdf_only]} only published as PDF"
      exit 1 if (result[:missing] + result[:changed]).positive?
      return
    end

    puts "Fetched #{result[:fetched]} chamber days into #{output_dir}/orig, #{result[:skipped]} were already saved, " \
         "#{result[:pdf_only]} are only published as PDF"
  end
end

Configuration.report_errors { FetchVic.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
