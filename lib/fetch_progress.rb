# frozen_string_literal: true

require "monitor"

# One progress bar for each year with days to fetch, drawn together at the bottom of a terminal and filled in one
# year at a time. Under them, a status says which state and what is being fetched, which request is being waited on and for how long,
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
    @doing = nil
    @waiting = nil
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
    write("")
  end

  # What is being fetched now.
  def doing(text)
    @doing = text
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
    @times = (@times + [@clock.call - started]).last(RECENT)
    write("")
  end

  def step(title)
    row = @rows.find { |r| r[:title] == title }
    return unless row

    row[:done] += 1
    write("")
  end

  # Leaves the bars on screen as they stand, without the status.
  def finish
    @lock.synchronize do
      clear
      @doing = nil
      @waiting = nil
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
    @drawn = lines.size
  end

  def bar(row)
    filled = WIDTH * row[:done] / row[:total]
    "#{row[:title]} |#{'=' * filled}#{' ' * (WIDTH - filled)}| #{row[:done]}/#{row[:total]}"
  end

  def status
    lines = []
    lines << "#{@state}: #{@doing}" if @doing
    lines << "Waiting #{seconds(@clock.call - @waiting[:started])} on #{@waiting[:url]}" if @waiting
    lines << response_times if @times.any?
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
