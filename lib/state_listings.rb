# frozen_string_literal: true

require "date"

# Discover days from the source, including sitting days that have never been downloaded.
# Load optional adapters only when their parliament is enabled on this host.
class StateListings
  def initialize(root, plan, today: Date.today)
    @root = root
    @plan = plan
    @today = today
  end

  def scan(state)
    case state
    when "nsw"
      require_relative "nsw_hansard"
      fetcher, client = state_fetcher(NswHansard.new)
      years(fetcher, 1991)
    when "vic"
      require_relative "vic_hansard"
      fetcher, client = state_fetcher(VicHansard.new)
      victoria(fetcher)
    when "sa"
      require_relative "sa_hansard"
      fetcher, client = state_fetcher(SaHansard.new)
      years(fetcher, 2007)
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
      source = FetchAct.new(output_dir: @root, from: Date.new(2024, 11, 6), to: @today,
                            speakers: ActSpeakers.new("data/act/members.csv"), offline: ENV.fetch("ACT_OFFLINE", nil))
      source.offer_days(@plan)
    when "nt"
      # NT Hansard runs by hand until its PDF parsing is sandboxed: openaustralia/openaustralia#1187.
      raise ArgumentError, "nt Hansard runs by hand only: use fetch-nt-pdfs.rb and parse-nt.rb (openaustralia/openaustralia#1187)"
    else
      raise ArgumentError, "No Hansard listing adapter for #{state}"
    end
    @plan.run
  ensure
    client&.close
  end

  private

  # A fetcher for the state, and its client to close afterwards.
  def state_fetcher(state)
    client = state.new_client
    [StateHansardFetcher.new(state: state, client: client, output_dir: @root), client]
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

  def years(source, first)
    start = Integer(ENV.fetch("STATE_FIRST_YEAR", first.to_s), 10)
    raise ArgumentError, "STATE_FIRST_YEAR must be between 1800 and #{@today.year}" unless start.between?(1800, @today.year)

    @today.year.downto(start) do |year|
      @plan.listing(year) { block_given? ? yield(year) : source.offer_year(@plan, year) }
    end
  end

  def check_files(state, files)
    missing = files.reject { |file| File.file?(File.expand_path("../#{file}", __dir__)) }
    return if missing.empty?

    raise ArgumentError, "#{state} Hansard is unavailable in this checkout. Missing #{missing.join(', ')}"
  end

  def victoria(source)
    month = Date.new(@today.year, @today.month)
    while month >= Date.new(2018, 12)
      @plan.listing(month) { source.offer_month(@plan, month, [month.next_month - 1, @today].min) }
      month = month.prev_month
    end
  end
end
