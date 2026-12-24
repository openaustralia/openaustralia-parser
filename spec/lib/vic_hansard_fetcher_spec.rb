# frozen_string_literal: true

require "spec_helper"
require "state_backfill"
require "tmpdir"
require "webmock/rspec"
require "vic_hansard_fetcher"

RSpec.describe VicHansardFetcher do
  subject(:fetcher) do
    described_class.new(output_dir: output_dir, delay: 0, logger: Logger.new(nil), sleeper: ->(seconds) { waits << seconds })
  end

  let(:output_dir) { Dir.mktmpdir }
  let(:waits) { [] }
  let(:hits) do
    [entry("HANSARD-1-99", 10, "HANSARD-1-10"), entry("HANSARD-2-99", 20, "HANSARD-2-10"),
     entry("HANSARD-3-99", 10, nil).merge("title" => "2 September 2026")]
  end

  def base
    "https://www.parliament.vic.gov.au"
  end

  def details
    "/parliamentary-activity/hansard/hansard-details"
  end

  def entry(id, house, first_page, status: "Final", pdf: "/4aa1a3/globalassets/a.pdf")
    { "id" => id, "title" => "24 September 2026", "date1" => "2026-09-24T01:00:00", "house" => house,
      "status" => status, "category" => house == 10 ? "Legislative Assembly" : "Legislative Council",
      "downloadButton" => { "href" => pdf },
      "onlineButton" => first_page && { "href" => "#{details}/#{first_page}" } }
  end

  # A fictional page: the day's table of contents and one paragraph.
  def page(id, contents)
    links = contents.map { |c| %(<li><a href="#{details}/#{c}#wysiwyg">Topic</a></li>) }.join
    proof = %(<div id="page-start" data-is-proof="false"></div>)
    contents = "<table-of-contents><ul>#{links}</ul></table-of-contents>"
    %(<html><body><main>#{proof}#{contents}<div class="HpsHansard"><p>#{id}</p></div></main></body></html>)
  end

  def listing_body(list = hits)
    JSON.generate("result" => { "totalMatching" => list.size, "hits" => list })
  end

  def assembly_day
    File.join(output_dir, "orig", "vic_legislative_assembly_debates", "2026-09-24")
  end

  def saved(day, id)
    Zlib.gunzip(File.binread(File.join(day, "pages", "#{id}.html.gz")))
  end

  def fetch_day
    fetcher.fetch(Date.new(2026, 9, 24), Date.new(2026, 9, 24))
  end

  before do
    stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body)
    stub_request(:get, "#{base}#{details}/HANSARD-1-10").to_return(body: page("HANSARD-1-10", %w[HANSARD-1-10 HANSARD-1-11]))
    stub_request(:get, "#{base}#{details}/HANSARD-1-11").to_return(body: page("HANSARD-1-11", %w[HANSARD-1-10 HANSARD-1-11]))
    stub_request(:get, "#{base}#{details}/HANSARD-2-10").to_return(body: page("HANSARD-2-10", %w[HANSARD-2-10]))
  end

  after { FileUtils.remove_entry(output_dir) }

  def counts(**given)
    { fetched: 0, skipped: 0, no_sitting: 0, too_recent: 0 }.merge(given)
  end

  def checked(**given)
    { missing: 0, skipped: 0, no_sitting: 0 }.merge(given)
  end

  def force_fetch_day
    described_class.new(output_dir: output_dir, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, refetch: :all)
                   .fetch(Date.new(2026, 9, 24), Date.new(2026, 9, 24))
  end

  it "offers both houses to the backfill without fetching unsupported days" do
    loaded = []
    plan = StateBackfill.new(root: output_dir, inventory: { "assembly" => {}, "council" => {} },
                             load_day: lambda { |path, _day|
                               loaded << path
                               3
                             }, limit: 2, today: Date.new(2026, 12, 31))
    fetcher.offer_month(plan, Date.new(2026, 9, 1), Date.new(2026, 9, 30))
    expect { plan.run }.to output(/2 chamber days pending/).to_stdout
    expect(loaded.map { |path| File.basename(File.dirname(path)) }).to contain_exactly("vic_legislative_assembly_debates", "vic_legislative_council_debates")
  end

  describe "#fetch" do
    context "with a month holding sitting days" do
      let!(:result) { fetcher.fetch(Date.new(2026, 9, 1), Date.new(2026, 9, 30)) }

      it "counts what it fetched, and marks every other day of the month as nothing to fetch" do
        expect(result).to eq(counts(fetched: 2, no_sitting: 58))
      end

      it "marks a PDF-only day with an empty file" do
        expect(File.size(File.join(output_dir, "orig", "vic_legislative_assembly_debates", "2026-09-02"))).to eq(0)
      end

      it "asks for the month by its dates" do
        expect(WebMock).to have_requested(:get, "#{base}/api/search/debate")
          .with(query: { page: "1", pageSize: "100", startDate: "2026-09-01", endDate: "2026-09-30" })
      end

      it "saves each page the contents list, gzipped" do
        expect(saved(assembly_day, "HANSARD-1-11")).to eq(page("HANSARD-1-11", %w[HANSARD-1-10 HANSARD-1-11]))
      end

      it "saves only the pages listed" do
        expect(Dir.children(File.join(assembly_day, "pages")).sort).to eq(%w[HANSARD-1-10.html.gz HANSARD-1-11.html.gz])
      end

      it "saves the listing entry" do
        expect(JSON.parse(File.read(File.join(assembly_day, "event.json")))).to include("id" => "HANSARD-1-99")
      end

      it "saves the Council in its own folder" do
        expect(File).to exist(File.join(output_dir, "orig", "vic_legislative_council_debates", "2026-09-24", "event.json"))
      end

      it "leaves no staging folder behind" do
        expect(Dir.glob(File.join(output_dir, "orig", "*", ".*"))).to be_empty
      end
    end

    context "when a range spans two months" do
      before { fetcher.fetch(Date.new(2026, 8, 20), Date.new(2026, 9, 5)) }

      it "asks for each whole month in the range" do
        expect(WebMock).to have_requested(:get, "#{base}/api/search/debate")
          .with(query: hash_including(startDate: "2026-08-01", endDate: "2026-08-31"))
      end
    end

    context "when the same day is fetched again" do
      before { fetch_day }

      it "skips it" do
        expect(fetch_day).to eq(counts(fetched: 0, skipped: 2))
      end

      it "skips it when only the PDF's address changed" do
        stub_request(:get, %r{#{base}/api/search/debate})
          .to_return(body: listing_body(hits.map { |h| h.merge("downloadButton" => { "href" => "/4bb000/new.pdf" }) }))
        expect(fetch_day).to eq(counts(fetched: 0, skipped: 2))
      end
    end

    context "when a proof has since become final" do
      before do
        stub_request(:get, %r{#{base}/api/search/debate})
          .to_return(body: listing_body(hits.map { |h| h.merge("status" => "Proof") }))
        fetch_day
        stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body)
      end

      it "skips the day, as the listing is cached" do
        expect(fetch_day).to eq(counts(skipped: 2))
      end

      it "fetches the day again with --force" do
        expect(force_fetch_day).to eq(counts(fetched: 2))
      end
    end

    context "when a page is not a Hansard page" do
      before { stub_request(:get, "#{base}#{details}/HANSARD-1-11").to_return(body: "<html>Not found</html>") }

      it "raises an error" do
        expect { fetch_day }.to raise_error(VicHansardFetcher::Error, /HANSARD-1-11 is not a Hansard page/)
      end

      it "leaves no day folder" do
        fetch_day rescue VicHansardFetcher::Error # rubocop:disable Style/RescueModifier
        expect(File).not_to exist(assembly_day)
      end
    end

    context "when a month lists more than a page of days" do
      before do
        stub_request(:get, %r{#{base}/api/search/debate})
          .to_return(body: JSON.generate("result" => { "totalMatching" => 101, "hits" => hits }))
      end

      it "raises an error" do
        expect { fetch_day }.to raise_error(VicHansardFetcher::Error, /more than 100 days/)
      end
    end

    context "when the server is busy once" do
      before do
        stub_request(:get, "#{base}#{details}/HANSARD-2-10").to_return({ status: 503 }, { body: page("HANSARD-2-10", %w[HANSARD-2-10]) })
      end

      it "waits and tries again" do
        fetch_day
        expect(waits).to eq([2])
      end
    end
  end

  describe "a PDF-only entry covering several days" do
    before do
      hits << entry("HANSARD-4-99", 10, nil).merge("title" => "8–10 September 2026", "date1" => "2026-09-08T00:00:00+00:00")
      stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body)
    end

    it "marks its first day as nothing to fetch" do
      fetcher.fetch(Date.new(2026, 9, 1), Date.new(2026, 9, 30))
      expect(File.size(File.join(output_dir, "orig", "vic_legislative_assembly_debates", "2026-09-08"))).to eq(0)
    end
  end

  describe "a PDF-only entry for both houses" do
    before do
      hits << entry("HANSARD-4-98", nil, nil).merge("title" => "9 July 1918 – 10 July 2026", "date1" => "1918-07-09T00:00:00+00:00")
      stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body)
    end

    it "is left out" do
      expect(fetcher.fetch(Date.new(2026, 9, 1), Date.new(2026, 9, 30))).to eq(counts(fetched: 2, no_sitting: 58))
    end
  end

  describe "#fetch with check" do
    let(:checker) { described_class.new(output_dir: output_dir, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, check: true) }

    def check_day
      checker.fetch(Date.new(2026, 9, 24), Date.new(2026, 9, 24))
    end

    it "counts days not saved yet as missing" do
      expect(check_day).to eq(checked(missing: 2, skipped: 0))
    end

    it "fetches nothing" do
      check_day
      expect(WebMock).not_to have_requested(:get, %r{#{details}/})
    end

    it "counts saved days as present" do
      fetch_day
      expect(check_day).to eq(checked(missing: 0, skipped: 2))
    end

    it "counts a saved day as present even when its listing has changed" do
      fetch_day
      stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body(hits.map { |h| h.merge("status" => "Proof") }))
      expect(check_day).to eq(checked(missing: 0, skipped: 2))
    end
  end

  describe "#fetch with refetch" do
    def refetch_day(mode)
      described_class.new(output_dir: output_dir, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, refetch: mode)
                     .fetch(Date.new(2026, 9, 24), Date.new(2026, 9, 24))
    end

    it "fetches every saved day again when forced" do
      fetch_day
      expect(refetch_day(:all)).to eq(counts(fetched: 2, skipped: 0))
    end

    it "skips final days with no proof page" do
      fetch_day
      expect(refetch_day(:proof)).to eq(counts(fetched: 0, skipped: 2))
    end

    it "fetches again a day the listing still calls a proof" do
      hits[0]["status"] = "Proof"
      stub_request(:get, %r{#{base}/api/search/debate}).to_return(body: listing_body)
      fetch_day
      expect(refetch_day(:proof)).to eq(counts(fetched: 1, skipped: 1))
    end

    it "fetches again a day with a page marked as a proof" do
      stub_request(:get, "#{base}#{details}/HANSARD-2-10")
        .to_return(body: page("HANSARD-2-10", %w[HANSARD-2-10]).sub('data-is-proof="false"', 'data-is-proof="true"'))
      fetch_day
      expect(refetch_day(:proof)).to eq(counts(fetched: 1, skipped: 1))
    end
  end
end
