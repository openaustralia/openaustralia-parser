# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "logger"
require "sentry-ruby"

require_relative "hansard_http_client"

# Fetches a state Parliament's Hansard and saves every response untouched under <output_dir>/orig. What differs between
# Parliaments lives in a state object (NswHansard, VicHansard, SaHansard); this class does the rest.
#
# Each chamber has a folder holding one entry per calendar day:
#
#   orig/nsw_legislative_council_debates/2026-11-19/   a sitting day, fetched
#   orig/nsw_legislative_council_debates/2026-11-18    an empty file: nothing to fetch (no sitting, or PDF only)
#   orig/nsw_listings/2026.json                        the Parliament's listing of sitting days, as it sent it
#
# Planning, and --check, make no requests: a day is missing when its chamber's folder has neither. Fetching reads the
# listing from the cache, asking the Parliament only when it isn't saved, or with --force. A missing day on the
# listing is fetched; one that isn't gets the empty file, once the listing is old enough to be sure of it.
#
# A day is fetched into a hidden staging folder beside it (.2026-11-19.partial) and only swapped into place once all of
# it has been fetched and checked. So a day folder is either complete or not there, and an interrupted run, a bad
# response or a correction can never leave a mix of old and new files.
#
# A state answers:
#   code                    such as "nsw", naming its listings folder (orig/nsw_listings) and its Sentry spans
#   name                    such as "New South Wales", for the status line
#   delay                   the seconds to wait before each request, unless told otherwise
#   new_client              a client for its site: a HansardHttpClient, or a SaChromeClient
#   chambers                its chambers' folder names
#   listing_key(date)       the cached listing that covers date, such as "2026" or "2026-09"
#   listing_url(key)        where to ask for that listing
#   listed_days(key, body)  [[date, chamber folder, entry], ...], entry nil when there is nothing to fetch
#   proof?(directory)       whether a saved day is still a proof, for --proof
#   chamber_name(entry)     the chamber's name, for the status line and Sentry
#   fetch_day(day)          fetches one chamber day into a Day's staging folder
#   backfill(entry, directory, fetcher)
#                           how StateBackfill should judge a listed day: { version:, draft:, changed: }
class StateHansardFetcher
  class Error < StandardError; end

  # A listing can lag the sittings while Hansard is published, so a day only gets the empty file once it is this many
  # days older than the listing it is missing from.
  SETTLE_DAYS = 30

  RETRIES = 4

  # One chamber day as a state fetches it: its listing entry, requests, and the staging folder. A file the state
  # doesn't save or read through here is left out of the day.
  class Day
    attr_reader :date, :entry

    def initialize(fetcher, date, entry, staging, fresh:, doing:)
      @fetcher = fetcher
      @date = date
      @entry = entry
      @staging = staging
      @fresh = fresh
      @doing = doing
      @kept = Set[]
    end

    def get(url)
      @fetcher.get(url)
    end

    # Starts the staging folder. What an interrupted run left is only kept for the same key, such as the listing
    # entry, as its files could otherwise be a proof that has since been corrected. A refetch keeps nothing.
    def stage(key)
      FileUtils.rm_rf(@staging) if @fresh || !File.exist?(key_path) || File.read(key_path) != key
      FileUtils.mkdir_p(@staging)
      StateHansardFetcher.save(key_path, key)
      @staged = true
    end

    # The file's body: the staged copy, or else what the block returns, saved first.
    def file(name)
      path = path(name)
      @kept << name
      return File.binread(path) if File.exist?(path)

      body = yield
      StateHansardFetcher.save(path, body)
      body
    end

    def save(name, body)
      @kept << name
      StateHansardFetcher.save(path(name), body)
    end

    def doing(text, part:)
      @fetcher.progress&.doing("#{@doing}: #{text}", part: part)
    end

    def files
      @kept.size
    end

    # Removes what the day no longer has, and the key. Returns the folder.
    def finish
      raise Error, "#{@date} was never staged" unless @staged

      Dir.glob("**/*", base: @staging).each do |name|
        path = path(name)
        File.delete(path) if File.file?(path) && !@kept.include?(name)
      end
      File.delete(key_path)
      @staging
    end

    private

    def key_path
      path(".key")
    end

    def path(name)
      File.join(@staging, name)
    end
  end

  # Writes to a temporary name first, so an interrupted run never leaves a half-written file that looks complete.
  def self.save(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite("#{path}.tmp", body)
    File.rename("#{path}.tmp", path)
  end

  def self.read_json(path)
    File.exist?(path) ? JSON.parse(File.read(path)) : nil
  rescue JSON::ParserError
    nil
  end

  attr_reader :progress

  # client: answers get(url) with [status, body], raising a HansardHttpClient::Error when there is no answer.
  # delay: seconds to wait before each request, so a long run stays gentle on the Parliament's server.
  # sleeper: called with the seconds to wait, replaced in specs.
  # check: list the days with no file yet, making no requests.
  # refetch: :all to ask for the listings and fetch every day again, or :proof to fetch again the days still a proof.
  # progress: a FetchProgress, shown for each year's days to fetch.
  # today: the last day there can be anything for, replaced in specs.
  def initialize(state:, client:, output_dir:, delay: state.delay, logger: Logger.new($stdout),
                 sleeper: Kernel.method(:sleep), check: false, refetch: nil, progress: nil, today: Date.today)
    @state = state
    @client = client
    @orig_dir = File.join(output_dir, "orig")
    @delay = delay
    @logger = logger
    @sleeper = sleeper
    @check = check
    @refetch = refetch
    @progress = progress
    @today = today
  end

  # Fetches every chamber's sitting days from from_date to to_date inclusive, and marks the days with nothing to fetch.
  # Plans every year from the files, then reads every year's listings, before fetching. Returns the counts. With check,
  # only counts the days with no file yet. If a year's listings fail, the earlier years are fetched before it raises.
  def fetch(from_date, to_date)
    to_date = [to_date, @today].min
    result = @check ? { missing: 0, skipped: 0, no_sitting: 0 } : { fetched: 0, skipped: 0, no_sitting: 0, too_recent: 0 }
    plans = (from_date.year..to_date.year).map do |year|
      [year, plan_year(year, [from_date, Date.new(year, 1, 1)].max, [to_date, Date.new(year, 12, 31)].min, result)]
    end
    return result if @check

    sittings = []
    failure = nil
    plans.each do |year, todo|
      sittings << [year, settle_year(year, todo, result)]
    rescue StandardError => e
      failure = e
      break
    end
    @progress&.plan(sittings.to_h { |year, days| [year.to_s, days.size] })
    sittings.each do |year, days|
      next if days.empty?

      @progress&.year(year.to_s)
      days.each do |date, chamber, entry|
        fetch_day(date, chamber, entry)
        result[:fetched] += 1
        @progress&.step(year.to_s)
      end
    end
    raise failure if failure

    result
  ensure
    @progress&.finish
  end

  # Offers the year's listed days to the shared update (StateBackfill), which picks the ones to download.
  def offer_year(plan, year)
    offer(plan, year.to_s, Date.new(year, 1, 1)..Date.new(year, 12, 31))
  end

  # Offers the listed days from first to last, which share one listing.
  def offer_month(plan, first, last)
    offer(plan, @state.listing_key(first), first..last)
  end

  # The body, once the server answers with success. Server trouble, rate limiting and no answer at all are tried again,
  # waiting longer each time.
  def get(url)
    attempts = 0
    begin
      @sleeper.call(@delay) if @delay.positive?
      status, body = request(url)
      raise Error, "#{url} returned #{status}" unless (200..299).cover?(status)

      body
    rescue HansardHttpClient::Error, Error => e
      attempts += 1
      raise if attempts > RETRIES || (e.is_a?(Error) && !e.message.match?(/returned (429|5\d\d)\z/))

      wait = 2**attempts
      @logger.warn "#{e.message}; trying again in #{wait} seconds"
      Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "#{@state.code}.retry", message: e.message, level: "warning",
                                                   data: { attempt: attempts, wait: wait }))
      @sleeper.call(wait)
      retry
    end
  end

  private

  # Asks for the listing afresh, as a correction can change a day already loaded, and offers each day there is
  # something to fetch for.
  def offer(plan, key, dates)
    path = File.join(@orig_dir, "#{@state.code}_listings", "#{key}.json")
    save_listing(path, key)
    @state.listed_days(key, File.read(path)).each do |date, chamber, entry|
      next unless entry && dates.cover?(date)

      terms = @state.backfill(entry, File.join(@orig_dir, chamber, date.to_s), self)
      plan.offer(date, chamber, terms.fetch(:version), draft: terms[:draft], changed: terms[:changed]) do
        fetch_day(date, chamber, entry)
      end
    end
  end

  # The year's [date, chamber] pairs to fetch, from the files alone.
  def plan_year(year, first, last, result)
    @logger.info "Checking for missing days in #{year}"
    @progress&.doing("checking for missing days in #{year}")
    before = result.dup
    todo = []
    (first..last).each do |date|
      @state.chambers.each do |chamber|
        todo << [date, chamber] if to_fetch?(date, chamber, File.join(@orig_dir, chamber, date.to_s), result)
      end
    end
    missing = @check ? result[:missing] - before[:missing] : todo.size
    @logger.info "#{year}: #{chamber_days(missing)} #{@check ? 'missing' : 'to fetch'}, " \
                 "#{result[:skipped] - before[:skipped]} we have, #{result[:no_sitting] - before[:no_sitting]} with no sitting"
    todo
  end

  # Whether to fetch the day, counting it otherwise. A day is saved once its folder has event.json, the last file a
  # fetch writes, so a folder left any other way is fetched again.
  def to_fetch?(date, chamber, path, result)
    if File.file?(File.join(path, "event.json"))
      return true if @refetch == :all || (@refetch == :proof && @state.proof?(path))

      @logger.info "#{date} #{chamber}: skipping, we already have it" unless @check
      result[:skipped] += 1
    elsif File.file?(path)
      return true if @refetch == :all

      result[:no_sitting] += 1
    elsif @check
      @logger.info "#{date} #{chamber}: missing"
      result[:missing] += 1
    else
      return true
    end
    false
  end

  # Reads the year's listings and marks the days with nothing to fetch. Returns the [date, chamber, entry] to fetch.
  def settle_year(year, todo, result)
    @progress&.doing("reading the listings for #{year}")
    sittings = {}
    settled = {}
    todo.map { |date, _| @state.listing_key(date) }.uniq.each do |key|
      days, settled[key] = listing(key, todo)
      days.each { |date, chamber, entry| sittings[[date, chamber]] = entry }
    end
    marked = 0
    to_fetch = todo.filter_map do |date, chamber|
      entry = sittings[[date, chamber]]
      next [date, chamber, entry] if entry

      if File.file?(File.join(@orig_dir, chamber, date.to_s, "event.json"))
        result[:skipped] += 1
      elsif sittings.key?([date, chamber]) || date <= settled[@state.listing_key(date)]
        mark_no_sitting(date, chamber, result)
        marked += 1
      else
        result[:too_recent] += 1
      end
      nil
    end
    @logger.info "#{year}: #{chamber_days(to_fetch.size)} to fetch, marked #{chamber_days(marked)} with nothing to fetch"
    to_fetch
  end

  # The listing's days, and the last date it is sure of. It is asked for when it isn't cached, with --force, with
  # --proof when a saved day is to be fetched again, or when it is too old to settle a day to fetch.
  def listing(key, todo)
    path = File.join(@orig_dir, "#{@state.code}_listings", "#{key}.json")
    fresh = @refetch == :all || !File.exist?(path) || (@refetch == :proof && refetching_saved?(key, todo))
    save_listing(path, key) if fresh
    days = @state.listed_days(key, File.read(path))
    if !fresh && unsettled?(key, todo, days, settled_through(path))
      save_listing(path, key)
      days = @state.listed_days(key, File.read(path))
    end
    [days, settled_through(path)]
  end

  def save_listing(path, key)
    @logger.info "Asking for the listing #{key}"
    body = get(@state.listing_url(key))
    # Raises for an error page or broken listing, before it can replace the cached one.
    @state.listed_days(key, body.dup.force_encoding(Encoding::UTF_8))
    self.class.save(path, body)
    FileUtils.touch(path, mtime: @today.to_time)
  end

  def settled_through(path)
    File.mtime(path).to_date - SETTLE_DAYS
  end

  def refetching_saved?(key, todo)
    todo.any? do |date, chamber|
      @state.listing_key(date) == key && File.file?(File.join(@orig_dir, chamber, date.to_s, "event.json"))
    end
  end

  # Whether a day to fetch under this key is neither listed nor old enough to mark.
  def unsettled?(key, todo, days, through)
    listed = days.to_set { |date, chamber, _| [date, chamber] }
    todo.any? { |date, chamber| @state.listing_key(date) == key && date > through && !listed.include?([date, chamber]) }
  end

  def mark_no_sitting(date, chamber, result)
    path = File.join(@orig_dir, chamber, date.to_s)
    FileUtils.mkdir_p(File.dirname(path))
    FileUtils.rm_rf(path) if File.directory?(path)
    File.write(path, "") unless File.exist?(path)
    result[:no_sitting] += 1
  end

  def fetch_day(date, chamber, entry)
    directory = File.join(@orig_dir, chamber, date.to_s)
    saved = File.directory?(directory)
    name = @state.chamber_name(entry)
    @logger.info "#{date} #{chamber}: fetching#{refetch_reason(saved)}"
    @progress&.doing("fetching #{date} #{name}")
    Sentry.with_child_span(op: "#{@state.code}.fetch_day", description: "#{date} #{name}") do |span|
      span&.set_data(:refetch, saved)
      staging = File.join(File.dirname(directory), ".#{date}.partial")
      day = Day.new(self, date, entry, staging, fresh: saved, doing: "fetching #{date} #{name}")
      @state.fetch_day(day)
      day.save("event.json", JSON.pretty_generate(entry))
      span&.set_data(:files, day.files)
      day.finish
      swap_in(staging, directory)
    end
  end

  def refetch_reason(saved)
    return "" unless saved

    { all: " again, as forced", proof: " again, it is still a proof" }.fetch(@refetch, " again")
  end

  # Puts the finished folder in place of the day's folder, if it has one. The old folder is moved aside first and put
  # back if the swap fails, so there is always a complete day to read.
  def swap_in(staging, directory)
    old = "#{staging}.old"
    FileUtils.rm_rf(old)
    File.rename(directory, old) if File.exist?(directory)
    begin
      File.rename(staging, directory)
    rescue SystemCallError
      File.rename(old, directory) if File.exist?(old)
      raise
    end
    FileUtils.rm_rf(old)
  end

  def request(url)
    status = nil
    body = nil
    Sentry.with_child_span(op: "http.client", description: "GET #{url}") do |span|
      status, body = @progress ? @progress.request(url) { @client.get(url) } : @client.get(url)
      span&.set_http_status(status)
    end
    [status, body]
  end

  def chamber_days(count)
    "#{count} chamber day#{'s' unless count == 1}"
  end
end
