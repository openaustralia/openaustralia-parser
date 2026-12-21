#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "open3"
require_relative "lib/state_backfill"
require_relative "lib/state_listings"

# Run from twfy's scripts/stateupdate with the sibling parser checkout.
class SyncState
  def initialize(state, root, artisan)
    @state = state
    @root = root
    @artisan = artisan
  end

  def run
    return sync if ENV["DRY_RUN"] == "1"

    locks = File.join(@root, "state-imports")
    FileUtils.mkdir_p(locks)
    File.open(File.join(locks, "#{@state}.lock"), "a") do |lock|
      abort "Already updating #{@state}" unless lock.flock(File::LOCK_EX | File::LOCK_NB)

      sync
    end
  end

  private

  def sync
    limit = Integer(ENV.fetch("STATE_BACKFILL_LIMIT", "20"), 10)
    abort "STATE_BACKFILL_LIMIT must be non-negative" if limit.negative?

    plan = StateBackfill.new(root: @root, inventory: inventory, load_day: method(:load_day),
                             dry_run: ENV["DRY_RUN"] == "1", limit: limit)
    StateListings.new(@root, plan).scan(@state)
  end

  def inventory(*options)
    data, status = Open3.capture2("php", @artisan, "hansard:state-days", @state, "--counts", *options)
    abort "Cannot read #{@state} inventory" unless status.success?

    JSON.parse(data)
  end

  def load_day(directory, day)
    return false unless system("php", @artisan, "hansard:load-#{@state}", directory)

    inventory("--date=#{day.date}").fetch(day.chamber).fetch(day.date.iso8601).fetch("count")
  end
end

exit SyncState.new(*ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
