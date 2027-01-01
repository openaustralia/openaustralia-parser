# frozen_string_literal: true

require "date"
require "digest"
require "fileutils"
require "json"

# Compare each published chamber-day with twfy. A saved download does not mean the
# database transaction succeeded. Keep the listing fingerprint only after loading.
class StateBackfill
  Day = Data.define(:date, :folder, :version, :draft, :download) do
    def chamber = folder.end_with?("_council_debates") ? "council" : "assembly"
    def key = "#{folder}/#{date}"
  end

  def initialize(root:, inventory:, load_day:, dry_run: false, limit: 20, dates: nil..nil, today: Date.today)
    @root = root
    @inventory = inventory
    @load_day = load_day
    @dry_run = dry_run
    @limit = limit
    @dates = dates
    @today = today
    @pending = {}
    @checks = {}
    @failed = false
  end

  # A failed listing must not discard the other years or count as an empty session.
  def listing(label)
    yield
  rescue StandardError => e
    failure(label, e)
  end

  def offer(date, folder, version, draft: nil, changed: nil, &download)
    return if date > @today || !@dates.cover?(date)

    day = Day.new(date, folder, Digest::SHA256.hexdigest(JSON.generate(version)), draft, download)
    status = @inventory.fetch(day.chamber)[date.iso8601]
    if status && status.fetch("status") == "final"
      return if draft

      if current?(day, status.fetch("count"))
        @checks[day] = changed if changed
        return
      end
    end

    @pending[day.key] = day unless @pending[day.key] && !@pending[day.key].draft && draft
  end

  def run
    check_corrections
    perform_jobs
    @failed ? 1 : 0
  end

  private

  # Rotate through final days whose annual listing can miss a correction.
  # Bound the extra requests separately so new days still get a turn.
  def check_corrections
    days = @checks.keys.sort_by { |day| last_attempt(day) }
    days = days.take(@limit) unless @limit.zero? || @dry_run
    days.each do |day|
      FileUtils.touch(receipt(day)) unless @dry_run
      if @checks.fetch(day).call
        @pending[day.key] = day
        File.write(receipt(day), "pending") unless @dry_run
      end
    rescue StandardError => e
      failure(day.key, e)
    end
  end

  def perform_jobs
    jobs = selected_jobs
    puts "#{@pending.size} chamber days pending, #{jobs.size} selected"
    jobs.each do |day|
      puts "#{day.key} (#{@inventory.fetch(day.chamber)[day.date.iso8601] || 'missing'})"
      process(day) unless @dry_run
    rescue StandardError => e
      failure(day.key, e)
    end
  end

  # Reserve part of a long backfill for retries and proof replacements. A
  # permanently broken day cannot monopolise the queue, even with a limit of one.
  def selected_jobs
    jobs = @pending.values.sort_by { |day| [last_attempt(day), -day.date.jd, day.folder] }
    return jobs if @dry_run || @limit.zero? || jobs.size <= @limit

    retries, fresh = jobs.partition { |day| File.file?(receipt(day)) }
    return jobs.take(@limit) if retries.empty? || fresh.empty?
    return [alternate(fresh.first, retries.first)] if @limit == 1

    (retries.take([1, @limit / 4].max) | jobs).take(@limit)
  end

  # sync-state holds the state lock. Alternate only when both queues have work.
  def alternate(fresh, retry_day)
    state = fresh.folder.split("_").first
    marker = File.join(@root, "state-imports", "#{state}.retry-next")
    if File.exist?(marker)
      File.delete(marker)
      retry_day
    else
      FileUtils.touch(marker)
      fresh
    end
  end

  def failure(label, error)
    @failed = true
    warn "#{label}: #{error.class}: #{error.message}"
  end

  def receipt(day) = File.join(@root, "state-imports", day.key)

  def current?(day, count)
    File.file?(receipt(day)) && File.read(receipt(day)) == "#{day.version}:#{count}"
  end

  # Give new gaps a turn even when a persistent proof or failed download consumes a slot.
  def last_attempt(day)
    path = receipt(day)
    File.file?(path) ? File.mtime(path).to_f : 0
  end

  def process(day)
    path = receipt(day)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "pending")
    day.download.call
    directory = File.join(@root, "orig", day.key)
    raise "No saved event" unless File.file?(File.join(directory, "event.json"))

    count = @load_day.call(directory, day)
    raise "Load failed" unless count.is_a?(Integer) && count.positive?

    File.write(path, "#{day.version}:#{count}")
  end
end
