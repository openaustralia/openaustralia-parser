#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "date"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/sa_chrome_client"
require_relative "lib/sa_hansard_fetcher"

# Saves Parliament of South Australia Hansard from the Parliament's Hansard Public API into <xml_path>/orig, through a
# headless Chrome (see lib/sa_chrome_client.rb). It only fetches: nothing is loaded, and nothing is written to the
# database.
class FetchSa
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
    options = { delay: 1.0 }

    OptionParser.new do |opts|
      opts.banner = <<~USAGE
        Usage: fetch-sa.rb [options] <from-date> [<to-date>]
            formatting of date:
              year-month-day or today or yesterday
      USAGE
      opts.on("--output-dir=PATH", "Save into PATH/orig instead of conf.xml_path/orig") do |path|
        options[:output_dir] = path
      end
      opts.on("--check", "Only list the days that are missing or changed since they were fetched; fetch nothing") do
        options[:check] = true
      end
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 1)") do |seconds|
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

    client = SaChromeClient.new
    begin
      result = SaHansardFetcher.new(output_dir: output_dir, client: client, delay: options[:delay], check: options[:check])
                               .fetch(from_date, to_date)
    ensure
      client.close
    end
    if options[:check]
      puts "#{result[:missing]} chamber days missing from #{output_dir}/orig, #{result[:changed]} changed since they were fetched, " \
           "#{result[:skipped]} saved and current"
      exit 1 if (result[:missing] + result[:changed]).positive?
      return
    end

    puts "Fetched #{result[:fetched]} chamber days into #{output_dir}/orig, #{result[:skipped]} were already saved"
  end
end

Configuration.report_errors { FetchSa.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
