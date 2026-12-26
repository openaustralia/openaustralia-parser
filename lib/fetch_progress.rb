# frozen_string_literal: true

require "io/console"
require "monitor"

# One progress bar for each year with days to fetch, drawn together at the bottom of a terminal and filled in one
# year at a time. The year being fetched fills in part of a day as its topics come in, and says roughly how long it
# has left. Under the bars, a status says which state and what is being fetched, which request is being waited on and for how long,
# and how long recent requests took. It is also the logger's output, so log lines print above the bars instead of
# breaking them. Off a terminal, as under cron, there are no bars or status and the log lines carry on as before.
class FetchProgress
  WIDTH = 40
  RECENT = 20

  attr_reader :state

  # state: the state's name, at the start of the status, for whoever comes back to a long run.
  def initialize(state:, output: $stdout, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @state = state
    @output = output
    @clock = clock
    @rows = []
    @current = nil
    @part = 0.0
    @started = nil
    @doing = nil
    @waiting = nil
    @got = nil
    @times = []
    @drawn = 0
    @lock = Monitor.new
  end

  # Called by Logger with each formatted line.
  def write(text)
    @lock.synchronize do
      clear
      @output.write(text)
      draw
    end
  end

  def close; end

  # totals: each year's title and how many days it has to fetch. Years with none get no bar.
  def plan(totals)
    @rows = totals.filter_map { |title, total| { title: title, total: total, done: 0 } if total.positive? }
    @started = @clock.call
    write("")
  end

  # The year whose days are being fetched now.
  def year(title)
    @current = title
    @part = 0.0
    write("")
  end

  # What is being fetched now. part: how much of the day is done, from 0 to 1, so its year's bar moves within a day.
  def doing(text, part: nil)
    @doing = text
    @part = part if part
    write("")
  end

  # Runs the block as a request to url, showing it as waited on, with the time ticking, until it answers.
  def request(url)
    started = @clock.call
    @waiting = { url: url, started: started }
    write("")
    ticker = start_ticker
    yield
  ensure
    ticker&.kill
    @waiting = nil
    @got = { url: url, seconds: @clock.call - started }
    @times = (@times + [@got[:seconds]]).last(RECENT)
    write("")
  end

  def step(title)
    row = @rows.find { |r| r[:title] == title }
    return unless row

    row[:done] += 1
    @part = 0.0
    write("")
  end

  # Leaves the bars on screen as they stand, without the status.
  def finish
    @lock.synchronize do
      clear
      @doing = nil
      @waiting = nil
      @got = nil
      @current = nil
      @times = []
      draw
      @rows = []
      @drawn = 0
    end
  end

  private

  def drawing?
    @output.tty? && (@rows.any? || @doing)
  end

  # Redraws every second, so the time waited keeps counting while a slow request is out.
  def start_ticker
    return unless drawing?

    Thread.new do
      loop do
        sleep 1
        write("")
      end
    end
  end

  # Moves back up over the bars and status and clears them, so the next line prints where they were.
  def clear
    return unless @drawn.positive?

    @output.write("\e[#{@drawn}F\e[J")
    @drawn = 0
  end

  def draw
    return unless drawing?

    lines = @rows.map { |row| bar(row) } + status
    lines.each { |line| @output.write("#{line}\n") }
    @drawn = rows(lines)
  end

  # The terminal rows the lines take up, as a long one wraps onto more than one.
  def rows(lines)
    width = @output.winsize[1]
    width = 80 unless width.positive?
    lines.sum { |line| [line.length.fdiv(width).ceil, 1].max }
  end

  def bar(row)
    current = row[:title] == @current
    filled = (WIDTH * (row[:done] + (current ? @part : 0)) / row[:total]).floor
    line = "#{row[:title]} |#{'=' * filled}#{' ' * (WIDTH - filled)}| #{row[:done]}/#{row[:total]}"
    return line unless current

    left = time_left(row[:total] - row[:done] - @part)
    "#{line}  fetching#{", about #{left} left" if left}"
  end

  # Days done so far, counting the part of the day being fetched.
  def days_done
    @rows.sum { |row| row[:done] } + @part
  end

  # How long the given number of days might take, at the rate so far, or nil before there is a rate to go on.
  def time_left(days)
    return unless @started && days_done >= 0.05

    duration(days * (@clock.call - @started) / days_done)
  end

  def duration(seconds)
    minutes = (seconds / 60).round
    return "#{seconds.round}s" if minutes.zero?
    return "#{minutes}m" if minutes < 60

    format("%<hours>dh %<minutes>02dm", hours: minutes / 60, minutes: minutes % 60)
  end

  def status
    lines = []
    lines << "#{@state}: #{@doing}" if @doing
    if @waiting
      lines << "Waiting #{seconds(@clock.call - @waiting[:started])} on #{@waiting[:url]}"
    elsif @got
      lines << "Got #{@got[:url]} in #{seconds(@got[:seconds])}"
    end
    lines << response_times if @times.any?
    total = @rows.sum { |row| row[:total] }
    left = time_left(total - days_done) if @current
    lines << "About #{left} left for all #{total} chamber days" if left
    lines
  end

  def response_times
    "Responses: last #{seconds(@times.last)}, average #{seconds(@times.sum / @times.size)} " \
      "and slowest #{seconds(@times.max)} over the last #{@times.size}"
  end

  def seconds(value)
    format("%.1fs", value)
  end
end
