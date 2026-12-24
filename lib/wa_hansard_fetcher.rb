# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "logger"
require "nokogiri"
require "securerandom"
require "sentry-ruby"

require_relative "wa_chrome_client"

# Fetches Parliament of Western Australia Hansard and saves each chamber's sitting day untouched under
# <output_dir>/orig, one folder per chamber per day:
#
#   orig/wa_legislative_assembly_debates/2026-11-26/event.json   the sitting calendar's entry for the chamber's day
#   orig/wa_legislative_assembly_debates/2026-11-26/day.xml      the whole day's Hansard, as the site sent it
#
# The site's Hansard calendar lists a year's sitting days at /hansard/search/calendar/calendar/{year}, and each
# chamber's day is one XML file at /hansard/daily/{houseCode}/{date}/download/dailyxml. The XML starts in 2021: earlier
# days, and a few later ones, are only PDFs, which are logged and left alone.
#
# A day whose saved XML is published in its final form is not fetched again, unless refetch is set. A day saved while
# it was still a draft is fetched again on every run until it is published.
class WaHansardFetcher
  class Error < StandardError; end

  BASE_URL = "#{WaChromeClient::SITE}/hansard".freeze

  # Estimates committees and joint sittings have house codes too, but only the chambers are fetched.
  HOUSE_DIRECTORIES = {
    "lh" => "wa_legislative_assembly_debates",
    "uh" => "wa_legislative_council_debates"
  }.freeze

  RETRIES = 4

  # These Assembly links cover several days of estimates answers. Use the
  # published XML for 23 May 2024 despite the missing calendar flag.
  ESTIMATES_SUPPLEMENTS = %w[2021-09-23 2022-05-26 2023-05-25].freeze

  def self.daily_event(date, event)
    return event unless event["houseCode"] == "lh" && !event["hasXml"] && event["hasPdf"]
    return if ESTIMATES_SUPPLEMENTS.include?(date.iso8601)

    date == Date.new(2024, 5, 23) ? event.merge("hasXml" => true) : event
  end

  # client: answers get(url) with [status, body]; a WaChromeClient, or a fake in specs.
  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # refetch: fetch published days again, in case the Parliament has corrected them.
  # sleeper: called with the seconds to wait, replaced in specs.
  def initialize(output_dir:, client:, delay: 1.0, refetch: false, logger: Logger.new($stdout),
                 sleeper: Kernel.method(:sleep))
    @lock_path = File.join(output_dir, "state-imports", "wa.lock")
    @orig_dir = File.join(output_dir, "orig")
    @client = client
    @delay = delay
    @refetch = refetch
    @logger = logger
    @sleeper = sleeper
  end

  # Fetches both chambers' sitting days from from_date to to_date inclusive. Returns how many chamber days were fetched,
  # how many were already saved in their final form, and how many have no XML to fetch.
  def fetch(from_date, to_date)
    # sync-state.rb holds this same lock through download and database load.
    # The manual command must acquire it before recovery or staging starts.
    FileUtils.mkdir_p(File.dirname(@lock_path))
    File.open(@lock_path, "a") do |lock|
      raise Error, "Already updating wa" unless lock.flock(File::LOCK_EX | File::LOCK_NB)

      fetch_range(from_date, to_date)
    end
  end

  private

  def fetch_range(from_date, to_date)
    result = { fetched: 0, skipped: 0, no_xml: 0 }
    (from_date.year..to_date.year).each do |year|
      sittings(year).each do |date, event|
        next unless (from_date..to_date).cover?(date)

        event = self.class.daily_event(date, event)
        next unless event

        result[fetch_chamber_day(date, event)] += 1
      end
    end
    result
  end

  # The year's chamber days, as [date, event] pairs, where the event is the calendar's entry for the chamber.
  def sittings(year)
    JSON.parse(get("search/calendar/calendar/#{year}")).flat_map do |sitting|
      date = Date.iso8601(sitting.fetch("sittingDate").to_s[0, 10])
      sitting.fetch("events").select { |event| HOUSE_DIRECTORIES.key?(event["houseCode"]) }.map do |event|
        [date, event.merge("sittingDate" => date.to_s)]
      end
    end
  rescue JSON::ParserError, KeyError, TypeError, NoMethodError, Date::Error => e
    raise Error, "The sitting calendar for #{year} was not what was expected: #{e.message}"
  end

  # Returns :fetched, :skipped or :no_xml.
  def fetch_chamber_day(date, event)
    house = HOUSE_DIRECTORIES.fetch(event["houseCode"])
    unless event["hasXml"]
      @logger.info "#{date} #{house}: no XML, only #{event['hasPdf'] ? 'a PDF' : 'nothing'}"
      return :no_xml
    end

    directory = File.join(@orig_dir, house, date.to_s)
    restore_day(directory)
    return :skipped if !@refetch && published_xml?(directory, date, event)

    @logger.info "#{date} #{house}: fetching#{' again' if File.directory?(directory)}"
    Sentry.with_child_span(op: "wa.fetch_day", description: "#{date} #{event['houseCode']}") do
      xml = get("daily/#{event['houseCode']}/#{date}/download/dailyxml")
      stage = check_day(xml, date, event)
      raise Error, "Refusing to replace published Hansard with a proof" if stage != "published" && published_xml?(directory, date, event, include_pdf: true)

      save_day(directory, event, xml)
    end
    :fetched
  end

  # Makes sure the body is the whole day's Hansard for the chamber and date asked for, so a response cut short, or a
  # page that isn't the Hansard, is never saved.
  def check_day(xml, date, event)
    header = Nokogiri::XML(xml, &:strict).at_xpath("/hansard/header")
    raise Error, "#{event['houseCode']} #{date} is not Hansard XML" unless header

    day = header.at_xpath("date/@date").to_s[0, 10]
    house = header.at_xpath("house")&.text.to_s.strip
    return header.at_xpath("reviewStage")&.text&.strip if day == date.to_s && house == event["houseName"]

    raise Error, "#{event['houseCode']} #{date} gave the Hansard of #{house.inspect} on #{day.inspect}"
  rescue Nokogiri::XML::SyntaxError
    raise Error, "#{event['houseCode']} #{date} is not Hansard XML"
  end

  def backup_path(directory)
    File.join(File.dirname(directory), ".#{File.basename(directory)}.old")
  end

  def restore_day(directory)
    backup = backup_path(directory)
    File.rename(backup, directory) if !File.exist?(directory) && File.directory?(backup)
  end

  def published_xml?(directory, date, event, include_pdf: false)
    metadata = JSON.parse(File.read(File.join(directory, "event.json")))
    return false unless metadata.is_a?(Hash) && metadata["sittingDate"] == date.to_s && metadata["houseCode"] == event["houseCode"]
    return false unless include_pdf || (metadata["hasXml"] && metadata["sourceFormat"] != "pdf")

    check_day(File.read(File.join(directory, "day.xml")), date, event) == "published"
  rescue Errno::ENOENT, JSON::ParserError, Error
    false
  end

  # Keep the XML and its source together. Hidden staging and backup folders
  # must never be picked up by a recursive import.
  def save_day(directory, event, xml, pdf = nil)
    parent = File.dirname(directory)
    staging = File.join(parent, ".#{File.basename(directory)}-#{SecureRandom.hex(8)}.tmp")
    backup = backup_path(directory)
    FileUtils.mkdir_p(parent)
    Dir.mkdir(staging)
    begin
      File.binwrite(File.join(staging, "day.pdf"), pdf) if pdf
      File.binwrite(File.join(staging, "day.xml"), xml)
      File.write(File.join(staging, "event.json"), JSON.pretty_generate(event))
      FileUtils.rm_rf(backup) if File.directory?(directory)
      File.rename(directory, backup) if File.directory?(directory)
      File.rename(staging, directory)
    ensure
      File.rename(backup, directory) if !File.exist?(directory) && File.directory?(backup)
      FileUtils.rm_rf(staging)
    end
    FileUtils.rm_rf(backup)
  end

  # Writes to a temporary name first, so an interrupted run never leaves a half-written file that looks complete.
  def save(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite("#{path}.tmp", body)
    File.rename("#{path}.tmp", path)
  end

  def get(path)
    address = "#{BASE_URL}/#{path}"
    attempts = 0
    begin
      @sleeper.call(@delay) if @delay.positive?
      status, body = @client.get(address)
      raise Error, "#{address} returned #{status}" unless status == 200

      body
    rescue WaChromeClient::Unavailable
      raise
    rescue Error, WaChromeClient::Error => e
      attempts += 1
      raise if attempts > RETRIES || !retryable?(e)

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "wa.retry", message: e.message, level: "warning",
                                                   data: { attempt: attempts, wait: wait }))
      @sleeper.call(wait)
      retry
    end
  end

  # Only server trouble, rate limiting and a browser that couldn't get an answer are worth another try. Anything else,
  # such as a 404, will not change.
  def retryable?(error)
    !error.is_a?(Error) || error.message.match?(/returned (429|5\d\d)\z/)
  end
end
