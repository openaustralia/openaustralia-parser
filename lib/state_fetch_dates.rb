# frozen_string_literal: true

require "date"

# The days a state fetch script covers: the dates it was given, every day since FIRST_DATE with --all, or else the
# current month so far.
module StateFetchDates
  FIRST_DATE = Date.new(2010, 1, 1)

  USAGE = <<~USAGE.freeze
    [options] [<from-date> [<to-date>]]
        With no dates, the current month so far. With --all, every day since #{FIRST_DATE}.
        Days we already have are skipped, unless --force or --proof, or for NSW and Victoria the
        Parliament's listing shows the day was corrected since.
        formatting of date:
          year-month-day or today or yesterday
  USAGE

  # Returns [from_date, to_date]. Raises ArgumentError with a message for the person running the script.
  def self.range(args, all: false, today: Date.today)
    raise ArgumentError, "Give --all or dates, not both" if all && !args.empty?
    raise ArgumentError, "Need to supply no dates, one or two" if args.size > 2
    return [FIRST_DATE, today] if all
    return [Date.new(today.year, today.month, 1), today] if args.empty?

    from_date = parse(args[0], today)
    [from_date, args.size == 1 ? from_date : parse(args[1], today)]
  end

  def self.parse(text, today)
    case text
    when "today" then today
    when "yesterday" then today - 1
    else Date.parse(text)
    end
  rescue Date::Error
    raise ArgumentError, "Not a date: #{text}"
  end
end
