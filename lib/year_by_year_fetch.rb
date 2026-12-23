# frozen_string_literal: true

require "date"
require "fileutils"

# The fetch loop the state Hansard fetchers share.
#
# Under <output_dir>/orig, each chamber has a folder holding one entry per calendar day:
#
#   orig/nsw_legislative_council_debates/2026-11-19/   a sitting day, fetched
#   orig/nsw_legislative_council_debates/2026-11-18    an empty file: nothing to fetch (no sitting, or PDF only)
#   orig/nsw_listings/2026.json                        the Parliament's listing of sitting days, as it sent it
#
# Planning, and --check, make no requests: a day is missing when its chamber's folder has neither. Fetching reads the
# listing from the cache, asking the Parliament only when it isn't saved, or with --force. A missing day on the
# listing is fetched; one that isn't gets the empty file, once the listing is old enough to be sure of it.
#
# The including class provides @check, @refetch, @logger, @progress, @orig_dir and @today, and:
#   LISTING_DIRECTORY           the folder under orig/ for its cached listings
#   chambers                    its chambers' folder names
#   listing_key(date)           the cached listing that covers date, such as "2026" or "2026-09"
#   request_listing(key)        that listing, as the Parliament sends it
#   listed_days(key, body)      [[date, chamber folder, entry], ...], entry nil when there is nothing to fetch
#   proof?(directory)           whether a saved day is still a proof, for --proof
#   fetch_chamber_day(date, entry)
module YearByYearFetch
  # A listing can lag the sittings while Hansard is published, so a day only gets the empty file once it is this many
  # days older than the listing it is missing from.
  SETTLE_DAYS = 30

  private

  # Plans every year from the files, then fetches. Returns the counts.
  def fetch_years(from_date, to_date)
    to_date = [to_date, @today].min
    result = @check ? { missing: 0, skipped: 0, no_sitting: 0 } : { fetched: 0, skipped: 0, no_sitting: 0, too_recent: 0 }
    plans = (from_date.year..to_date.year).map do |year|
      [year, plan_year(year, [from_date, Date.new(year, 1, 1)].max, [to_date, Date.new(year, 12, 31)].min, result)]
    end
    return result if @check

    @progress&.plan(plans.to_h { |year, todo| [year.to_s, todo.size] })
    plans.each do |year, todo|
      next if todo.empty?

      @progress&.year(year.to_s)
      fetch_year(year, todo, result)
    end
    result
  ensure
    @progress&.finish
  end

  # The year's [date, chamber] pairs to fetch, from the files alone.
  def plan_year(year, first, last, result)
    @logger.info "Checking for missing days in #{year}"
    @progress&.doing("checking for missing days in #{year}")
    before = result.dup
    todo = []
    (first..last).each do |date|
      chambers.each do |chamber|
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
      return true if @refetch == :all || (@refetch == :proof && proof?(path))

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

  def fetch_year(year, todo, result)
    sittings = {}
    settled = {}
    todo.map { |date, _| listing_key(date) }.uniq.each do |key|
      days, settled[key] = listing(key, todo)
      days.each { |date, chamber, entry| sittings[[date, chamber]] = entry }
    end
    marked = 0
    todo.each do |date, chamber|
      if sittings.key?([date, chamber]) && sittings[[date, chamber]]
        fetch_chamber_day(date, sittings[[date, chamber]])
        result[:fetched] += 1
      elsif File.file?(File.join(@orig_dir, chamber, date.to_s, "event.json"))
        result[:skipped] += 1
      elsif sittings.key?([date, chamber]) || date <= settled[listing_key(date)]
        mark_no_sitting(date, chamber, result)
        marked += 1
      else
        result[:too_recent] += 1
      end
      @progress&.step(year.to_s)
    end
    @logger.info "#{year}: marked #{chamber_days(marked)} with nothing to fetch" if marked.positive?
  end

  # The listing's days, and the last date it is sure of. It is asked for when it isn't cached, with --force, with
  # --proof when a saved day is to be fetched again, or when it is too old to settle a day to fetch.
  def listing(key, todo)
    path = File.join(@orig_dir, self.class::LISTING_DIRECTORY, "#{key}.json")
    fresh = @refetch == :all || !File.exist?(path) || (@refetch == :proof && refetching_saved?(key, todo))
    save_listing(path, key) if fresh
    days = listed_days(key, File.read(path))
    if !fresh && unsettled?(key, todo, days, settled_through(path))
      save_listing(path, key)
      days = listed_days(key, File.read(path))
    end
    [days, settled_through(path)]
  end

  def save_listing(path, key)
    @logger.info "Asking for the listing #{key}"
    body = request_listing(key)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite("#{path}.tmp", body)
    # Raises for an error page or broken listing, before it can replace the cached one.
    listed_days(key, File.read("#{path}.tmp"))
    File.rename("#{path}.tmp", path)
    FileUtils.touch(path, mtime: @today.to_time)
  end

  def settled_through(path)
    File.mtime(path).to_date - SETTLE_DAYS
  end

  def refetching_saved?(key, todo)
    todo.any? do |date, chamber|
      listing_key(date) == key && File.file?(File.join(@orig_dir, chamber, date.to_s, "event.json"))
    end
  end

  # Whether a day to fetch under this key is neither listed nor old enough to mark.
  def unsettled?(key, todo, days, through)
    listed = days.to_set { |date, chamber, _| [date, chamber] }
    todo.any? { |date, chamber| listing_key(date) == key && date > through && !listed.include?([date, chamber]) }
  end

  def mark_no_sitting(date, chamber, result)
    path = File.join(@orig_dir, chamber, date.to_s)
    FileUtils.mkdir_p(File.dirname(path))
    FileUtils.rm_rf(path) if File.directory?(path)
    File.write(path, "") unless File.exist?(path)
    result[:no_sitting] += 1
  end

  # Runs a request through the progress display, so it shows what is being waited on and how long requests take.
  def watched(url, &)
    @progress ? @progress.request(url, &) : yield
  end

  def chamber_days(count)
    "#{count} chamber day#{'s' unless count == 1}"
  end
end
