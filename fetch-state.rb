#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/lib"
require "date"
require "optparse"

require_relative "lib/configuration"
require_relative "lib/state_fetch_dates"
require_relative "lib/fetch_progress"
require_relative "lib/state_hansard_fetcher"
require_relative "lib/nsw_hansard"
require_relative "lib/vic_hansard"
require_relative "lib/sa_hansard"

# Saves a state Parliament's Hansard into <xml_path>/orig. It only fetches: nothing is parsed or loaded, and nothing is
# written to the database.
class FetchState
  STATES = { "nsw" => NswHansard, "vic" => VicHansard, "sa" => SaHansard }.freeze

  def initialize(args)
    @args = args
  end

  def run
    state = STATES[@args.shift]
    options = {}

    parser = OptionParser.new do |opts|
      opts.banner = "Usage: fetch-state.rb #{StateFetchDates::USAGE}"
      opts.on("--all", "Fetches every day since #{StateFetchDates::FIRST_DATE}, skipping any we already have") do
        options[:all] = true
      end
      opts.on("--force", "Fetches again, even if we already have this") do
        options[:refetch] = :all
      end
      opts.on("--proof", "Fetches again any day we have that is still a proof") do
        options[:refetch] = :proof
      end
      opts.on("--output-dir=PATH", "Save into PATH/orig instead of conf.xml_path/orig") do |path|
        options[:output_dir] = path
      end
      opts.on("--check", "Lists the days we don't have yet, and fetches nothing") do
        options[:check] = true
      end
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 0.5, or 1 for SA)") do |seconds|
        options[:delay] = seconds
      end
    end
    parser.parse!(@args)

    unless state
      puts parser.help
      exit 1
    end
    state = state.new

    if options[:check] && options[:refetch]
      puts "--check fetches nothing, so it can't take --force or --proof"
      exit 1
    end

    begin
      from_date, to_date = StateFetchDates.range(@args, all: options[:all])
    rescue ArgumentError => e
      puts e.message
      exit 1
    end
    output_dir = options[:output_dir] || Configuration.new.xml_path
    progress = FetchProgress.new(state: state.name)

    client = state.new_client
    begin
      result = StateHansardFetcher.new(state: state, client: client, output_dir: output_dir,
                                       delay: options[:delay] || state.delay, check: options[:check],
                                       refetch: options[:refetch], progress: progress,
                                       logger: Logger.new(progress, progname: state.name)).fetch(from_date, to_date)
    ensure
      client.close
    end
    if options[:check]
      puts "#{result[:missing]} chamber days missing from #{output_dir}/orig, #{result[:skipped]} we have, " \
           "#{result[:no_sitting]} with no sitting"
      exit 1 if result[:missing].positive?
      return
    end

    puts "Fetched #{result[:fetched]} chamber days into #{output_dir}/orig, #{result[:skipped]} we already had, " \
         "#{result[:no_sitting]} with no sitting, #{result[:too_recent]} too recent to tell yet"
  end
end

Configuration.report_errors { FetchState.new(ARGV).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
