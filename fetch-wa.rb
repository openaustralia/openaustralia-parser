#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "date"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/wa_chrome_client"
require_relative "lib/wa_hansard_fetcher"

# Saves Parliament of Western Australia Hansard, one XML file per chamber per sitting day, into <xml_path>/orig, through
# a headless Chrome (see lib/wa_chrome_client.rb). It only fetches: nothing is loaded, and nothing is written to the
# database.
class FetchWa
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
    @configuration = Configuration.new
    Configuration.report_errors { fetch }
  end

  def fetch
    options = { delay: 1.0, refetch: false }

    OptionParser.new do |opts|
      opts.banner = <<~USAGE
        Usage: fetch-wa.rb [options] <from-date> [<to-date>]
            formatting of date:
              year-month-day or today or yesterday
      USAGE
      opts.on("--output-dir=PATH", "Save into PATH/orig instead of conf.xml_path/orig") do |path|
        options[:output_dir] = path
      end
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 1)") do |seconds|
        options[:delay] = seconds
      end
      opts.on("--refetch", "Fetch days already saved in their final form again") do
        options[:refetch] = true
      end
    end.parse!(@args)

    unless [1, 2].include?(@args.size)
      puts "Need to supply one or two dates"
      exit 1
    end

    from_date = parse_date(@args[0])
    to_date = @args.size == 1 ? from_date : parse_date(@args[1])
    output_dir = options[:output_dir] || @configuration.xml_path

    client = WaChromeClient.new
    begin
      result = WaHansardFetcher.new(output_dir: output_dir, client: client, delay: options[:delay],
                                    refetch: options[:refetch]).fetch(from_date, to_date)
    ensure
      client.close
    end
    puts "Fetched #{result[:fetched]} chamber days into #{output_dir}/orig, #{result[:skipped]} were already saved, " \
         "#{result[:no_xml]} have no XML"
  end
end

FetchWa.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
