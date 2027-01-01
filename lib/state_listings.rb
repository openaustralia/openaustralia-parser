# frozen_string_literal: true

require "date"

# Discover days from the source, including sitting days that have never been downloaded.
# Load optional adapters only when their parliament is enabled on this host.
class StateListings
  # Only asks a source for the years or months in dates. The plan leaves out the other days in them.
  def initialize(root, plan, today: Date.today, dates: nil..nil, by_hand: false)
    @root = root
    @plan = plan
    @today = today
    @dates = dates
    @by_hand = by_hand
  end

  def scan(state)
    case state
    when "nsw"
      require_relative "nsw_hansard_fetcher"
      years(NswHansardFetcher.new(output_dir: @root), 1991)
    when "vic"
      require_relative "vic_hansard_fetcher"
      victoria(VicHansardFetcher.new(output_dir: @root))
    when "sa"
      require_relative "sa_hansard_fetcher"
      client = SaChromeClient.new
      years(SaHansardFetcher.new(output_dir: @root, client: client), 2007)
    when "wa"
      check_files(state, %w[lib/wa_chrome_client.rb lib/wa_hansard_fetcher.rb lib/wa_pdf_day.rb])
      require_relative "../adapters/wa_state_listings"
      client = WaChromeClient.new
      source = WaStateListings.new(output_dir: @root, client: client, refetch: true)
      archive = ENV.fetch("WA_ARCHIVE_DIR", nil)
      wa_years(source) unless ENV["WA_OFFLINE"] == "1"
      raise ArgumentError, "WA_OFFLINE requires WA_ARCHIVE_DIR" if ENV["WA_OFFLINE"] == "1" && !archive

      source.offer_archive(@plan, archive) if archive
    when "act"
      require_relative "../fetch-act"
      source = FetchAct.new(output_dir: @root, from: first(Date.new(2024, 11, 6)), to: last,
                            speakers: ActSpeakers.new("data/act/members.csv"), offline: ENV.fetch("ACT_OFFLINE", nil))
      source.offer_days(@plan)
    when "nt"
      # NT Hansard runs by hand until its PDF parsing is sandboxed: openaustralia/openaustralia#1187.
      raise ArgumentError, "nt Hansard runs by hand only: use make update-nt (openaustralia/openaustralia#1187)" unless @by_hand

      require_relative "../adapters/nt_state_listings"
      NtStateListings.new(@root).offer_days(@plan)
    else
      raise ArgumentError, "No Hansard listing adapter for #{state}"
    end
    @plan.run
  ensure
    client&.close
  end

  private

  def last = [@dates.end, @today].compact.min

  def first(earliest)
    return earliest unless @dates.begin

    warn "This source starts at #{earliest}, so earlier days are left out" if @dates.begin < earliest
    [@dates.begin, earliest].max
  end

  # A browser that cannot reach the site cannot list any of the historical
  # calendars either. Report the failure once and still process local PDFs.
  def wa_years(source)
    years(source, WaStateListings::XML_START.year) do |year|
      source.offer_year(@plan, year)
    rescue WaChromeClient::Unavailable => e
      @plan.listing(year) { raise e }
      return
    end
  end

  def years(source, first_year)
    start = Integer(ENV.fetch("STATE_FIRST_YEAR", first_year.to_s), 10)
    raise ArgumentError, "STATE_FIRST_YEAR must be between 1800 and #{@today.year}" unless start.between?(1800, @today.year)

    last.year.downto(first(Date.new(start)).year) do |year|
      @plan.listing(year) { block_given? ? yield(year) : source.offer_year(@plan, year) }
    end
  end

  def check_files(state, files)
    missing = files.reject { |file| File.file?(File.expand_path("../#{file}", __dir__)) }
    return if missing.empty?

    raise ArgumentError, "#{state} Hansard is unavailable in this checkout. Missing #{missing.join(', ')}"
  end

  def victoria(source)
    month = Date.new(last.year, last.month)
    start = first(Date.new(2018, 12))
    while month >= Date.new(start.year, start.month)
      @plan.listing(month) { source.offer_month(@plan, month, [month.next_month - 1, @today].min) }
      month = month.prev_month
    end
  end
end
