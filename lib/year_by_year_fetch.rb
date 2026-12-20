# frozen_string_literal: true

# The fetch loop the state Hansard fetchers share. Every year in the range is planned before anything is fetched, so
# the progress display can show each year's days to fetch from the start.
#
# The including class provides @check, @logger and @progress, and:
#   assess(date, entry)  :fetch, or [:fetch, extra...] with what the fetch needs, or the outcome to count (:skipped,
#                        or with check :missing)
#   fetch_chamber_day(date, entry, *extra)
module YearByYearFetch
  private

  # Yields each year in turn for its [[date, entry], ...], asked for while planning that year. Counts into result, and
  # returns it.
  def fetch_years(years, result, &days_in)
    plans = years.map do |year|
      @logger.info "Checking for missing days in #{year}"
      @progress&.doing("checking for missing days in #{year}")
      [year, plan_year(year, days_in.call(year), result)]
    end
    return result if @check

    @progress&.plan(plans.to_h { |year, todo| [year.to_s, todo.size] })
    plans.each do |year, todo|
      todo.each do |date, entry, *extra|
        fetch_chamber_day(date, entry, *extra)
        result[:fetched] += 1
        @progress&.step(year.to_s)
      end
    end
    result
  ensure
    @progress&.finish
  end

  # The year's days to fetch, each with what assess gave for it.
  def plan_year(year, days, result)
    todo = days.filter_map do |date, entry|
      outcome, *extra = assess(date, entry)
      result[outcome] += 1 unless outcome == :fetch
      [date, entry, *extra] if outcome == :fetch
    end
    @logger.info "#{year}: #{chamber_days(todo.size)} to fetch, #{days.size - todo.size} we already have" unless @check || days.empty?
    todo
  end

  # Runs a request through the progress display, so it shows what is being waited on and how long requests take.
  def watched(url, &)
    @progress ? @progress.request(url, &) : yield
  end

  def chamber_days(count)
    "#{count} chamber day#{'s' unless count == 1}"
  end
end
