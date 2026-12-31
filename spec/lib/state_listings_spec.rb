# frozen_string_literal: true

require "open3"
require "state_listings"
require "nsw_hansard_fetcher"
require "vic_hansard_fetcher"
require "sa_hansard_fetcher"
require_relative "../../adapters/nt_state_listings"
require_relative "../../adapters/wa_state_listings"
require_relative "../../fetch-act"

RSpec.describe StateListings do
  it "reports a missing optional downloader before loading its adapter" do
    allow(File).to receive(:file?).and_call_original
    allow(File).to receive(:file?).with(%r{/wa_pdf_day.rb\z}).and_return(false)
    listings = described_class.new("unused", nil)
    expect { listings.scan("wa") }.to raise_error(ArgumentError, /wa Hansard is unavailable.*wa_pdf_day/)
  end

  it "leaves NT Hansard to be run by hand" do
    expect { described_class.new("unused", nil).scan("nt") }.to raise_error(ArgumentError, /nt Hansard runs by hand only/)
  end

  describe "#scan" do
    # Records each listing it is asked for, and runs it, noting a failure as StateBackfill does.
    let(:plan_class) do
      Class.new do
        attr_reader :keys, :failed, :ran

        def initialize
          @keys = []
          @failed = []
        end

        def listing(key)
          @keys << key
          yield
        rescue StandardError
          @failed << key
        end

        def run = @ran = true
      end
    end
    let(:plan) { plan_class.new }

    def listings(today = Date.new(2026, 3, 1), **) = described_class.new("root", plan, today: today, **)

    def with_env(values) = stub_const("ENV", ENV.to_h.merge(values))

    it "lists each NSW year back from this one, then runs the plan" do
      with_env("STATE_FIRST_YEAR" => "2024")
      fetcher = instance_double(NswHansardFetcher, offer_year: nil)
      allow(NswHansardFetcher).to receive(:new).with(output_dir: "root").and_return(fetcher)
      listings.scan("nsw")
      expect([plan.keys, plan.ran]).to eq([[2026, 2025, 2024], true])
      expect(fetcher).to have_received(:offer_year).with(plan, 2024)
    end

    it "only lists the NSW years in the dates" do
      fetcher = instance_double(NswHansardFetcher, offer_year: nil)
      allow(NswHansardFetcher).to receive(:new).and_return(fetcher)
      listings(dates: Date.new(2023, 11, 1)..Date.new(2024, 2, 1)).scan("nsw")
      expect(plan.keys).to eq([2024, 2023])
    end

    it "says when the dates start before the source does" do
      allow(NswHansardFetcher).to receive(:new).and_return(instance_double(NswHansardFetcher, offer_year: nil))
      expect { listings(dates: Date.new(1980, 1, 1)..Date.new(1992, 1, 1)).scan("nsw") }.to output(/starts at 1991-01-01/).to_stderr
      expect(plan.keys).to eq([1992, 1991])
    end

    it "only lists the Victorian months in the dates" do
      allow(VicHansardFetcher).to receive(:new).and_return(instance_double(VicHansardFetcher, offer_month: nil))
      listings(dates: Date.new(2025, 9, 20)..Date.new(2025, 10, 5)).scan("vic")
      expect(plan.keys).to eq([Date.new(2025, 10, 1), Date.new(2025, 9, 1)])
    end

    it "offers NT days when a person runs it" do
      source = instance_double(NtStateListings, offer_days: nil)
      allow(NtStateListings).to receive(:new).with("root").and_return(source)
      listings(by_hand: true).scan("nt")
      expect(source).to have_received(:offer_days).with(plan)
      expect(plan.ran).to be true
    end

    it "rejects a STATE_FIRST_YEAR outside 1800 to this year" do
      with_env("STATE_FIRST_YEAR" => "2027")
      allow(NswHansardFetcher).to receive(:new).and_return(instance_double(NswHansardFetcher))
      expect { listings.scan("nsw") }.to raise_error(ArgumentError, /STATE_FIRST_YEAR must be between 1800 and 2026/)
    end

    it "lists each Victorian month back to December 2018, ending this month today" do
      fetcher = instance_double(VicHansardFetcher, offer_month: nil)
      allow(VicHansardFetcher).to receive(:new).and_return(fetcher)
      listings(Date.new(2019, 2, 15)).scan("vic")
      expect(plan.keys).to eq([Date.new(2019, 2, 1), Date.new(2019, 1, 1), Date.new(2018, 12, 1)])
      expect(fetcher).to have_received(:offer_month).with(plan, Date.new(2019, 2, 1), Date.new(2019, 2, 15))
    end

    it "closes the SA browser when it's done" do
      with_env("STATE_FIRST_YEAR" => "2026")
      client = instance_double(SaChromeClient, close: nil)
      allow(SaChromeClient).to receive(:new).and_return(client)
      allow(SaHansardFetcher).to receive(:new).and_return(instance_double(SaHansardFetcher, offer_year: nil))
      listings.scan("sa")
      expect(client).to have_received(:close)
    end

    context "with WA" do
      let(:client) { instance_double(WaChromeClient, close: nil) }
      let(:source) { instance_double(WaStateListings, offer_year: nil, offer_archive: nil) }

      before do
        allow(WaChromeClient).to receive(:new).and_return(client)
        allow(WaStateListings).to receive(:new).and_return(source)
      end

      it "lists each year back to the first with XML" do
        listings(Date.new(2022, 6, 1)).scan("wa")
        expect(plan.keys).to eq([2022, 2021])
      end

      it "stops listing years once the browser can't reach the site" do
        allow(source).to receive(:offer_year).and_raise(WaChromeClient::Unavailable, "no browser")
        listings(Date.new(2022, 6, 1)).scan("wa")
        expect([plan.keys, plan.failed]).to eq([[2022, 2022], [2022]])
      end

      it "offers a saved archive" do
        with_env("WA_ARCHIVE_DIR" => "/archive")
        listings(Date.new(2022, 6, 1)).scan("wa")
        expect(source).to have_received(:offer_archive).with(plan, "/archive")
      end

      it "needs an archive to run offline" do
        with_env("WA_OFFLINE" => "1")
        expect { listings.scan("wa") }.to raise_error(ArgumentError, /WA_OFFLINE requires WA_ARCHIVE_DIR/)
      end
    end

    it "offers ACT days from the Eleventh Assembly" do
      source = instance_double(FetchAct, offer_days: nil)
      allow(ActSpeakers).to receive(:new).and_return(instance_double(ActSpeakers))
      allow(FetchAct).to receive(:new).with(hash_including(from: Date.new(2024, 11, 6), to: Date.new(2026, 3, 1))).and_return(source)
      listings.scan("act")
      expect(source).to have_received(:offer_days).with(plan)
    end

    it "only asks for the ACT days in the dates" do
      dates = Date.new(2025, 5, 1)..Date.new(2025, 5, 31)
      allow(ActSpeakers).to receive(:new).and_return(instance_double(ActSpeakers))
      allow(FetchAct).to receive(:new).and_return(instance_double(FetchAct, offer_days: nil))
      listings(dates: dates).scan("act")
      expect(FetchAct).to have_received(:new).with(hash_including(from: dates.begin, to: dates.end))
    end

    it "has no adapter for an unknown state" do
      expect { listings.scan("qld") }.to raise_error(ArgumentError, /No Hansard listing adapter for qld/)
    end
  end

  it "opens script/console without requiring optional state downloaders" do
    script = File.expand_path("../../script/console", __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, script, stdin_data: "exit\n")
    expect(status).to be_success, output
  end
end
