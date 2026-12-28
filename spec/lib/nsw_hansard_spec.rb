# frozen_string_literal: true

require "spec_helper"
require "state_backfill"
require "tmpdir"
require "webmock/rspec"
require "nsw_hansard"

RSpec.describe NswHansard do
  subject(:fetcher) { build(sleeper: ->(seconds) { waits << seconds }) }

  let(:output_dir) { Dir.mktmpdir }

  let(:waits) { [] }

  let(:listing) do
    [
      { "date" => "2026-03-05", "style" => "", "tooltip" => "", "Events" => [
        { "Chamber" => "Legislative Assembly", "PdfDocId" => "HANSARD-1-20", "TocDocId" => "HANSARD-1-10", "Uncorrected" => true },
        { "Chamber" => "Legislative Council", "PdfDocId" => "HANSARD-2-20", "TocDocId" => "HANSARD-2-10", "Uncorrected" => false }
      ] },
      { "date" => "2026-02-03", "style" => "", "tooltip" => "", "Events" => [
        { "Chamber" => "Legislative Assembly", "PdfDocId" => "HANSARD-1-08", "TocDocId" => "HANSARD-1-01", "Uncorrected" => false }
      ] }
    ]
  end

  def build(**)
    StateHansardFetcher.new(state: described_class.new, client: HansardHttpClient.new, output_dir: output_dir, delay: 0,
                            logger: Logger.new(nil), sleeper: ->(_) {}, **)
  end

  def base
    "https://api.parliament.nsw.gov.au/api/hansard/search"
  end

  def assembly_day
    File.join(output_dir, "orig", "nsw_legislative_assembly_debates", "2026-03-05")
  end

  def council_day
    File.join(output_dir, "orig", "nsw_legislative_council_debates", "2026-03-05")
  end

  def staging_day
    File.join(output_dir, "orig", "nsw_legislative_assembly_debates", ".2026-03-05.partial")
  end

  def assembly_entry(uncorrected: true)
    { "date" => "2026-03-05", "style" => "", "tooltip" => "", "Chamber" => "Legislative Assembly",
      "PdfDocId" => "HANSARD-1-20", "TocDocId" => "HANSARD-1-10", "Uncorrected" => uncorrected }
  end

  def save_staging(uncorrected:, fragment: "<hansard>saved earlier</hansard>")
    FileUtils.mkdir_p(File.join(staging_day, "fragments"))
    File.write(File.join(staging_day, ".key"), JSON.generate(assembly_entry(uncorrected: uncorrected)))
    File.write(File.join(staging_day, "fragments", "HANSARD-1-11.xml"), fragment)
  end

  def fetch_day
    fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
  end

  def correct_the_draft
    listing[0]["Events"][0]["Uncorrected"] = false
    stub_request(:get, "#{base}/year/2026").to_return(body: JSON.generate(listing))
  end

  def toc(*ids)
    topics = ids.map { |id| %(<topic uid="#{id}" ref="1"><topicinfo><text>A fictional bill</text></topicinfo></topic>) }
    %(<hansard.toc sid="HANSARD-1-09"><proceeding>#{topics.join}</proceeding></hansard.toc>)
  end

  before do
    stub_request(:get, "#{base}/year/2026").to_return(body: JSON.generate(listing))
    stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: toc("HANSARD-1-11", "HANSARD-1-12"))
    stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-2-10").to_return(body: toc("HANSARD-2-11"))
    stub_request(:get, %r{#{base}/daily/fragment/HANSARD-\d-\d+}).to_return { |request| { body: "<hansard>#{request.uri.path.split('/').last}</hansard>" } }
  end

  after { FileUtils.remove_entry(output_dir) }

  def counts(**given)
    { fetched: 0, skipped: 0, no_sitting: 0, too_recent: 0 }.merge(given)
  end

  def checked(**given)
    { missing: 0, skipped: 0, no_sitting: 0 }.merge(given)
  end

  def force_fetch_day
    build(refetch: :all)
      .fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
  end

  it "offers both houses to the backfill without fetching unsupported days" do
    loaded = []
    plan = StateBackfill.new(root: output_dir, inventory: { "assembly" => {}, "council" => {} },
                             load_day: lambda { |path, _day|
                               loaded << path
                               3
                             }, limit: 2, today: Date.new(2026, 12, 31))
    fetcher.offer_year(plan, 2026)
    expect { plan.run }.to output(/3 chamber days pending/).to_stdout
    expect(loaded.map { |path| File.basename(File.dirname(path)) }).to contain_exactly("nsw_legislative_assembly_debates", "nsw_legislative_council_debates")
  end

  describe "#fetch" do
    context "with a range holding one sitting date" do
      let!(:result) { fetcher.fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 31)) }

      it "counts the chamber days it fetched" do
        expect(result).to eq(counts(fetched: 2, no_sitting: 60))
      end

      it "saves each chamber in its own folder" do
        expect(File).to exist(File.join(council_day, "toc.xml"))
      end

      it "saves the table of contents as the API sent it" do
        expect(File.read(File.join(assembly_day, "toc.xml"))).to eq(toc("HANSARD-1-11", "HANSARD-1-12"))
      end

      it "saves one file for each topic" do
        expect(Dir.children(File.join(assembly_day, "fragments")).sort).to eq(["HANSARD-1-11.xml", "HANSARD-1-12.xml"])
      end

      it "saves a fragment as the API sent it" do
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>HANSARD-1-11</hansard>")
      end

      it "saves the listing entry, with its draft flag" do
        expect(JSON.parse(File.read(File.join(assembly_day, "event.json")))).to include("Uncorrected" => true, "date" => "2026-03-05")
      end

      it "leaves out dates outside the range" do
        expect(Dir.exist?(File.join(output_dir, "orig", "nsw_legislative_assembly_debates", "2026-02-03"))).to be(false)
      end

      it "leaves no temporary files behind" do
        expect(Dir.glob(File.join(output_dir, "**", "*.tmp"))).to be_empty
      end

      it "leaves no staging folder behind" do
        expect(Dir.glob(File.join(output_dir, "orig", "*", ".*.partial*"))).to be_empty
      end

      it "leaves no listing marker in the finished day" do
        expect(File).not_to exist(File.join(assembly_day, ".key"))
      end
    end

    context "when the same range is fetched again" do
      before { fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5)) }

      it "skips days that are saved and unchanged" do
        expect(fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))).to eq(counts(fetched: 0, skipped: 2))
      end

      it "makes no further requests for them" do
        WebMock.reset_executed_requests!
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        expect(WebMock).not_to have_requested(:get, %r{daily/})
      end
    end

    context "when a draft has since been corrected" do
      before do
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        listing[0]["Events"][0]["Uncorrected"] = false
        stub_request(:get, "#{base}/year/2026").to_return(body: JSON.generate(listing))
        stub_request(:get, %r{#{base}/daily/fragment/HANSARD-1-11}).to_return(body: "<hansard>corrected</hansard>")
      end

      it "skips it, as the listing is cached" do
        expect(fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))).to eq(counts(skipped: 2))
      end

      it "fetches every chamber day again with --force" do
        expect(force_fetch_day).to eq(counts(fetched: 2))
      end

      it "replaces the saved fragments with --force" do
        force_fetch_day
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>corrected</hansard>")
      end
    end

    context "when an earlier run stopped part way through the same listing" do
      before do
        save_staging(uncorrected: true)
        fetch_day
      end

      it "keeps the fragments it already has" do
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>saved earlier</hansard>")
      end

      it "fetches the missing ones" do
        expect(File).to exist(File.join(assembly_day, "fragments", "HANSARD-1-12.xml"))
      end

      it "leaves no staging folder behind" do
        expect(Dir.exist?(staging_day)).to be(false)
      end
    end

    context "when an earlier run was for a draft that has since been corrected" do
      before do
        save_staging(uncorrected: true)
        correct_the_draft
        fetch_day
      end

      it "does not keep the draft's fragments" do
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>HANSARD-1-11</hansard>")
      end
    end

    context "when the earlier run left a day folder with no listing entry" do
      before do
        FileUtils.mkdir_p(File.join(assembly_day, "fragments"))
        File.write(File.join(assembly_day, "fragments", "HANSARD-1-99.xml"), "<hansard>left by an old run</hansard>")
        fetch_day
      end

      it "replaces the folder" do
        expect(Dir.children(File.join(assembly_day, "fragments")).sort).to eq(["HANSARD-1-11.xml", "HANSARD-1-12.xml"])
      end
    end

    context "when a correction removes a topic" do
      before do
        fetch_day
        correct_the_draft
        stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: toc("HANSARD-1-11"))
        force_fetch_day
      end

      it "removes its fragment when fetched again" do
        expect(Dir.children(File.join(assembly_day, "fragments"))).to eq(["HANSARD-1-11.xml"])
      end
    end

    context "when fetching a correction fails" do
      before do
        fetch_day
        correct_the_draft
        stub_request(:get, "#{base}/daily/fragment/HANSARD-1-12").to_return(status: 400)
        begin
          fetch_day
        rescue described_class::Error
          nil
        end
      end

      it "keeps the day it already had" do
        expect(JSON.parse(File.read(File.join(assembly_day, "event.json")))).to include("Uncorrected" => true)
      end

      it "keeps its fragments" do
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-12.xml"))).to eq("<hansard>HANSARD-1-12</hansard>")
      end
    end

    context "when the server fails once" do
      before do
        stub_request(:get, "#{base}/daily/fragment/HANSARD-1-11").to_return({ status: 503 }, { body: "<hansard>second try</hansard>" })
      end

      it "tries again, waiting between tries" do
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        expect(waits).to include(2)
      end

      it "saves the later response" do
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>second try</hansard>")
      end
    end

    context "when the connection fails once" do
      [Errno::ETIMEDOUT, OpenSSL::SSL::SSLError].each do |error|
        it "tries again after #{error}" do
          stub_request(:get, "#{base}/daily/fragment/HANSARD-1-11").to_raise(error).then.to_return(body: "<hansard>second try</hansard>")
          fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
          expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>second try</hansard>")
        end
      end
    end

    context "when the API says a document is unknown" do
      before { stub_request(:get, "#{base}/daily/fragment/HANSARD-1-12").to_return(status: 400) }

      it "stops without trying again" do
        expect { fetch_day }.to raise_error(described_class::Error, /400/)
      end

      it "does not create the day's folder" do
        begin
          fetch_day
        rescue described_class::Error
          nil
        end
        expect(Dir.exist?(assembly_day)).to be(false)
      end

      it "has already marked the days with no sitting" do
        begin
          fetcher.fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 5))
        rescue described_class::Error
          nil
        end
        expect(File.size(File.join(output_dir, "orig", "nsw_legislative_assembly_debates", "2026-03-04"))).to eq(0)
      end

      it "keeps what it fetched for a later run" do
        begin
          fetch_day
        rescue described_class::Error
          nil
        end
        expect(File).to exist(File.join(staging_day, "fragments", "HANSARD-1-11.xml"))
      end
    end

    context "when the table of contents is not the expected XML" do
      it "raises an error for an HTML page" do
        stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: "<html><body>Oops</body></html>")

        expect { fetch_day }.to raise_error(described_class::Error, /does not start with hansard.toc/)
      end

      it "raises an error for an empty body" do
        stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: "")

        expect { fetch_day }.to raise_error(described_class::Error, /not XML|does not start/)
      end

      it "does not create the day's folder" do
        stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: "<html></html>")
        begin
          fetch_day
        rescue described_class::Error
          nil
        end
        expect(Dir.exist?(assembly_day)).to be(false)
      end
    end

    context "when the table of contents lists no topics" do
      it "raises an error" do
        stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: toc)

        expect { fetch_day }.to raise_error(described_class::Error, /no topics/)
      end
    end

    context "when a topic id is not a Hansard document id" do
      before { stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-10").to_return(body: toc("../../../evil")) }

      it "stops without asking for it" do
        expect { fetch_day }.to raise_error(described_class::Error, /unexpected topic id/)
        expect(WebMock).not_to have_requested(:get, %r{daily/fragment})
      end
    end

    context "when a fragment is not XML" do
      before { stub_request(:get, "#{base}/daily/fragment/HANSARD-1-11").to_return(body: "<p>Service unavailable") }

      it "raises an error" do
        expect { fetch_day }.to raise_error(described_class::Error, /Fragment HANSARD-1-11 is not XML/)
      end

      it "does not save it" do
        begin
          fetch_day
        rescue described_class::Error
          nil
        end
        expect(File).not_to exist(File.join(staging_day, "fragments", "HANSARD-1-11.xml"))
      end
    end

    context "with a chamber it does not know" do
      before do
        listing[0]["Events"][0]["Chamber"] = "Joint Sitting"
        stub_request(:get, "#{base}/year/2026").to_return(body: JSON.generate(listing))
      end

      it "raises an error naming the chamber" do
        expect { fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5)) }.to raise_error(described_class::Error, /Joint Sitting/)
      end
    end

    context "when a later year's listing fails" do
      before do
        listing.each { |day| day["date"] = day["date"].sub("2026", "2025") }
        stub_request(:get, "#{base}/year/2025").to_return(body: JSON.generate(listing))
        stub_request(:get, "#{base}/year/2026").to_return(status: 500)
      end

      it "fetches the earlier years before raising" do
        expect { fetcher.fetch(Date.new(2025, 3, 5), Date.new(2026, 3, 5)) }
          .to raise_error(StateHansardFetcher::Error, /500/)
        expect(File).to exist(File.join(assembly_day.sub("2026-03-05", "2025-03-05"), "event.json"))
      end
    end
  end

  describe "Sentry instrumentation" do
    let(:transactions) { [] }
    let(:spans) { transactions.first.spans }

    before do
      sent = transactions
      Sentry.init do |config|
        config.dsn = "http://key@sentry.example.com/1"
        config.traces_sample_rate = 1.0
        config.background_worker_threads = 0
        config.send_client_reports = false
        config.before_send_transaction = lambda { |event, _hint|
          sent << event
          nil
        }
      end
      transaction = Sentry.start_transaction(op: "cli.script", name: "fetch-state.rb nsw")
      Sentry.get_current_scope.set_span(transaction)
      fetch_day
      transaction.finish
    end

    after { Sentry.close }

    it "adds a span for each chamber day" do
      expect(spans.select { |span| span[:op] == "nsw.fetch_day" }.map { |span| span[:description] }).to eq(["2026-03-05 Legislative Assembly", "2026-03-05 Legislative Council"])
    end

    it "records how many files a day had" do
      day = spans.find { |span| span[:description] == "2026-03-05 Legislative Assembly" }
      expect(day[:data]).to include(files: 4)
    end

    it "adds a span for each request" do
      expect(spans.select { |span| span[:op] == "http.client" }.map { |span| span[:description] }).to include("GET #{base}/year/2026", "GET #{base}/daily/fragment/HANSARD-1-11")
    end

    it "records each request's status" do
      expect(spans.select { |span| span[:op] == "http.client" }.map { |span| span[:data]["http.response.status_code"] }.uniq).to eq([200])
    end
  end

  describe "#fetch with check" do
    let(:checker) { build(check: true) }

    def check_day
      checker.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
    end

    it "counts days not saved yet as missing" do
      expect(check_day).to eq(checked(missing: 2, skipped: 0))
    end

    it "fetches nothing" do
      check_day
      expect(WebMock).not_to have_requested(:get, %r{daily/})
    end

    it "counts saved days as present" do
      fetch_day
      expect(check_day).to eq(checked(missing: 0, skipped: 2))
    end

    it "counts a saved day as present even when its listing has changed" do
      fetch_day
      correct_the_draft
      expect(check_day).to eq(checked(missing: 0, skipped: 2))
    end
  end

  describe "#fetch with refetch" do
    def refetch_day(mode)
      build(refetch: mode)
        .fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
    end

    before { fetch_day }

    it "fetches every saved day again when forced" do
      expect(refetch_day(:all)).to eq(counts(fetched: 2, skipped: 0))
    end

    it "fetches again only the days still uncorrected with proof" do
      expect(refetch_day(:proof)).to eq(counts(fetched: 1, skipped: 1))
    end

    it "asks for the listing again, so a finalised day is no longer a proof" do
      correct_the_draft
      refetch_day(:proof)

      expect(JSON.parse(File.read(File.join(assembly_day, "event.json")))["Uncorrected"]).to be(false)
    end

    it "asks for the proof day's topics again" do
      WebMock.reset_executed_requests!
      refetch_day(:proof)
      expect(WebMock).to have_requested(:get, "#{base}/daily/fragment/HANSARD-1-11")
    end
  end

  describe "the calendar of saved days" do
    def fetcher_on(today, **)
      build(today: today, **)
    end

    def day_path(chamber, date)
      File.join(output_dir, "orig", chamber, date)
    end

    def listing_cache
      File.join(output_dir, "orig", "nsw_listings", "2026.json")
    end

    let(:march) { [Date.new(2026, 3, 1), Date.new(2026, 3, 31)] }

    before do
      stub_request(:get, "#{base}/daily/tableofcontents/HANSARD-1-01").to_return(body: toc("HANSARD-1-02"))
    end

    context "when a month is fetched" do
      before { fetcher_on(Date.new(2026, 12, 21)).fetch(*march) }

      it "saves the listing as the API sent it" do
        expect(JSON.parse(File.read(listing_cache))).to eq(listing)
      end

      it "marks a day with no sitting with an empty file" do
        expect(File.size(day_path("nsw_legislative_assembly_debates", "2026-03-04"))).to eq(0)
      end

      it "finds the whole month saved or marked when checked, without a request" do
        WebMock.reset_executed_requests!
        expect(fetcher_on(Date.new(2026, 12, 21), check: true).fetch(*march)).to eq(checked(skipped: 2, no_sitting: 60))
        expect(WebMock).not_to have_requested(:get, /.*/)
      end

      it "reads the listing from the cache for the rest of the year" do
        WebMock.reset_executed_requests!
        fetcher_on(Date.new(2026, 12, 21)).fetch(Date.new(2026, 2, 1), Date.new(2026, 2, 28))
        expect(WebMock).not_to have_requested(:get, "#{base}/year/2026")
      end

      it "asks for the listing again with --force" do
        WebMock.reset_executed_requests!
        fetcher_on(Date.new(2026, 12, 21), refetch: :all).fetch(Date.new(2026, 2, 1), Date.new(2026, 2, 28))
        expect(WebMock).to have_requested(:get, "#{base}/year/2026").once
      end
    end

    context "when the Parliament answers with something that is not a listing" do
      before { stub_request(:get, "#{base}/year/2026").to_return(body: "<html>Unavailable</html>") }

      it "does not cache it" do
        expect { fetch_day }.to raise_error(described_class::Error, /not JSON/)
        expect(File).not_to exist(File.join(output_dir, "orig", "nsw_listings", "2026.json"))
      end
    end

    context "when days are too recent for the listing to be sure of" do
      let!(:result) { fetcher_on(Date.new(2026, 3, 10)).fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 10)) }

      it "fetches the sitting days and leaves the others unmarked" do
        expect(result).to eq(counts(fetched: 2, too_recent: 18))
      end

      it "writes no empty file for them" do
        expect(File).not_to exist(day_path("nsw_legislative_assembly_debates", "2026-03-04"))
      end
    end

    context "when the cached listing is too old to settle a day" do
      before do
        fetcher_on(Date.new(2026, 3, 10)).fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 10))
        WebMock.reset_executed_requests!
        fetcher_on(Date.new(2026, 6, 1)).fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 10))
      end

      it "asks for the listing again" do
        expect(WebMock).to have_requested(:get, "#{base}/year/2026").once
      end

      it "then marks the days" do
        expect(File.size(day_path("nsw_legislative_assembly_debates", "2026-03-04"))).to eq(0)
      end
    end

    context "when a day marked as no sitting turns out to be one" do
      before do
        FileUtils.mkdir_p(File.dirname(day_path("nsw_legislative_assembly_debates", "2026-03-05")))
        File.write(day_path("nsw_legislative_assembly_debates", "2026-03-05"), "")
        fetcher_on(Date.new(2026, 12, 21), refetch: :all).fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
      end

      it "fetches it in place of the empty file with --force" do
        expect(File).to exist(File.join(day_path("nsw_legislative_assembly_debates", "2026-03-05"), "event.json"))
      end
    end
  end
end
