# frozen_string_literal: true

require "ruby-progressbar"

# A progress bar for one year's days at a time. It is also the logger's output, so log lines print above the bar
# instead of breaking it. Off a terminal, as under cron, there is no bar and the log lines carry on as before.
class FetchProgress
  def initialize(output: $stdout)
    @output = output
    @bar = nil
  end

  # Called by Logger with each formatted line.
  def write(text)
    @bar ? @bar.log(text.chomp) : @output.write(text)
  end

  def close; end

  def start(title, total)
    return unless total.positive? && @output.tty?

    @bar = ProgressBar.create(title: title, total: total, output: @output, format: "%t |%B| %c/%C %e")
  end

  def step
    @bar&.increment
  end

  def finish
    @bar&.finish
    @bar = nil
  end
end
