# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "logger"
require "nokogiri"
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

  # client: answers get(url) with [status, body]; a WaChromeClient, or a fake in specs.
  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # refetch: fetch published days again, in case the Parliament has corrected them.
  # sleeper: called with the seconds to wait, replaced in specs.
  def initialize(output_dir:, client:, delay: 1.0, refetch: false, logger: Logger.new($stdout),
                 sleeper: Kernel.method(:sleep))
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
    result = { fetched: 0, skipped: 0, no_xml: 0 }
    (from_date.year..to_date.year).each do |year|
      sittings(year).each do |date, event|
        next unless (from_date..to_date).cover?(date)

        result[fetch_chamber_day(date, event)] += 1
      end
    end
    result
  end

  private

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
    saved = File.join(directory, "day.xml")
    return :skipped if !@refetch && File.exist?(saved) && published?(File.read(saved))

    @logger.info "#{date} #{house}: fetching#{' again' if File.exist?(saved)}"
    Sentry.with_child_span(op: "wa.fetch_day", description: "#{date} #{event['houseCode']}") do
      xml = get("daily/#{event['houseCode']}/#{date}/download/dailyxml")
      check_day(xml, date, event)
      save(File.join(directory, "event.json"), JSON.pretty_generate(event))
      save(saved, xml)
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
    return if day == date.to_s && house == event["houseName"]

    raise Error, "#{event['houseCode']} #{date} gave the Hansard of #{house.inspect} on #{day.inspect}"
  rescue Nokogiri::XML::SyntaxError
    raise Error, "#{event['houseCode']} #{date} is not Hansard XML"
  end

  def published?(xml)
    Nokogiri::XML(xml).at_xpath("/hansard/header/reviewStage")&.text&.strip == "published"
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
