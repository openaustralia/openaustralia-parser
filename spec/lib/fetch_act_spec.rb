# frozen_string_literal: true

require "webmock/rspec"
require "tmpdir"
require "state_backfill"
require_relative "../../fetch-act"

RSpec.describe FetchAct do
  subject(:fetcher) { described_class.new(output_dir: directory, from: Date.new(2025, 5, 6), to: Date.new(2026, 2, 3), speakers: nil, delay: 0, days: writer) }

  let(:directory) { Dir.mktmpdir }
  let(:writer) { instance_double(ActHansardDays, write: {}) }
  # The links on the page for 2025.
  let(:listing) do
    <<~HTML
      <a href="PDF/20250506.pdf">6 May</a>
      <a href="PDF/P250507.pdf">7 May</a>
      <a href="https://www.hansard.act.gov.au/hansard/11th-assembly/2025/PDF/20250507.pdf">7 May</a>
      <a href="PDF/20250505.pdf">5 May</a>
    HTML
  end

  def site = described_class::SITE
  def year_page(year) = "#{site}11th-assembly/#{year}/debates(PDF).htm"

  before do
    stub_request(:get, described_class::INDEX).to_return(body: <<~HTML)
      <a href="10th-assembly/2024/debates(PDF).htm">2024</a>
      <a href="11th-assembly/2025/debates(PDF).htm">2025</a>
      <a href="11th-assembly/2026/debates(PDF).htm">2026</a>
    HTML
    stub_request(:get, year_page(2025)).to_return(body: listing)
    stub_request(:get, year_page(2026)).to_return(body: %(<a href="PDF/tP260203.pdf">3 February</a>))
    stub_request(:get, %r{/PDF/.*\.pdf\z}).to_return(body: "%PDF-1.7\nsample")
  end

  after { FileUtils.remove_entry(directory) }

  describe "#offer_days" do
    it "reports an unreadable year and still offers the other years" do
      stub_request(:get, year_page(2025)).to_return(body: "<html>Service unavailable</html>")
      plan = StateBackfill.new(root: directory, inventory: { "assembly" => {} }, load_day: nil, dry_run: true, today: Date.new(2026, 2, 3))
      expect { fetcher.offer_days(plan) }.to output(/No sitting days found/).to_stderr
      expect { expect(plan.run).to eq(1) }.to output(/2026-02-03/).to_stdout
    end

    it "plans one version per day and downloads only selected PDFs" do
      plan = StateBackfill.new(root: directory, inventory: { "assembly" => {} }, load_day: ->(_, _) { 3 }, limit: 1, today: Date.new(2026, 2, 3))
      fetcher.offer_days(plan)
      expect(a_request(:get, %r{/PDF/})).not_to have_been_made
      allow(writer).to receive(:write) do |day|
        folder = File.join(directory, "orig", ActHansardDays::HOUSE_FOLDER, day.date.to_s)
        FileUtils.mkdir_p(folder)
        File.write(File.join(folder, "event.json"), "{}")
        {}
      end
      expect { plan.run }.to output(/3 chamber days pending, 1 selected/).to_stdout
      expect(a_request(:get, %r{/PDF/tP260203.pdf})).to have_been_made.once
    end
  end

  describe "#days" do
    it "lists the sitting days in the range, from the pages of the years it covers" do
      expect(fetcher.days.map { |day| [day.date.iso8601, day.draft] }).to eq([["2025-05-06", false], ["2025-05-07", false], ["2026-02-03", true]])
    end

    it "keeps where each PDF and its year's page are" do
      expect(fetcher.days.first.to_h.slice(:url, :index)).to eq(url: "#{site}11th-assembly/2025/PDF/20250506.pdf", index: year_page(2025))
    end

    it "does not read the pages of years outside the range" do
      fetcher.days
      expect(a_request(:get, "#{site}10th-assembly/2024/debates(PDF).htm")).not_to have_been_made
    end

    it "fails if the index stops listing Assembly years" do
      stub_request(:get, described_class::INDEX).to_return(body: "<html>Unavailable</html>")
      expect { fetcher.days }.to raise_error(described_class::Error, /No Assembly years/)
    end

    it "prefers an edited proof regardless of link order" do
      stub_request(:get, year_page(2026)).to_return(body: %(<a href="P260203.pdf">3 February</a><a href="tP260203.pdf">3 February</a>))
      expect(fetcher.days.last.url).to end_with("/tP260203.pdf")
    end

    it "names OpenAustralia when it asks" do
      fetcher.days
      expect(a_request(:get, described_class::INDEX).with(headers: { "User-Agent" => described_class::USER_AGENT })).to have_been_made
    end

    context "with a link that reads as another day than its PDF's name" do
      let(:listing) { %(<a href="PDF/20250506.pdf">7 May</a>) }

      it "raises an error" do
        expect { fetcher.days }.to raise_error(described_class::Error, /20250506\.pdf as "7 May"/)
      end
    end

    context "with a PDF whose name gives no date" do
      let(:listing) { %(<a href="PDF/20250506.pdf">6 May</a><a href="PDF/index.pdf">Index</a>) }

      it "says it skipped it" do
        expect { fetcher.days }.to output(/Skipped index\.pdf/).to_stderr
      end
    end
  end

  describe "#fetch" do
    it "reads saved listings and PDFs offline and keeps their official URLs" do
      year = File.join(directory, "11th-assembly/2025")
      FileUtils.mkdir_p(File.join(year, "PDF"))
      File.write(File.join(directory, "debates(PDF).htm"), %(<a href="11th-assembly/2025/debates(PDF).htm">2025</a>))
      File.write(File.join(year, "debates(PDF).htm"), %(<a href="PDF/20250506.pdf">6 May</a>))
      File.write(File.join(year, "PDF/20250506.pdf"), "%PDF-1.7")
      offline = described_class.new(output_dir: directory, from: Date.new(2025), to: Date.new(2026), speakers: nil, days: writer, offline: directory)
      expect { offline.fetch }.to output.to_stdout
      expect(writer).to have_received(:write).with(having_attributes(url: "#{site}11th-assembly/2025/PDF/20250506.pdf"))
      expect(a_request(:get, /.*/)).not_to have_been_made
    end

    it "saves each PDF under orig/act_pdfs and writes its day" do
      expect { fetcher.fetch }.to output.to_stdout
      expect(File.binread(File.join(directory, "orig", "act_pdfs", "20250507.pdf"))).to eq("%PDF-1.7\nsample")
      expect(writer).to have_received(:write).with(having_attributes(date: Date.new(2025, 5, 7), pdf: File.join(directory, "orig", "act_pdfs", "20250507.pdf")))
    end

    it "does not download a PDF it has already saved" do
      2.times { expect { fetcher.fetch }.to output.to_stdout }
      expect(a_request(:get, "#{site}11th-assembly/2025/PDF/20250506.pdf")).to have_been_made.once
    end

    it "does not save an error page as a PDF" do
      stub_request(:get, %r{/PDF/.*\.pdf\z}).to_return(body: "<html>Access denied</html>")
      expect { fetcher.fetch }.to raise_error(described_class::Error, /Not a PDF/)
      expect(Dir.exist?(File.join(directory, "orig", "act_pdfs"))).to be false
    end

    it "reports a day it couldn't read and goes on to the next" do
      allow(writer).to receive(:write).with(having_attributes(date: Date.new(2025, 5, 6))).and_raise(ActHansardParser::Error, "No start of business found")
      result = nil
      expect { result = fetcher.fetch }.to output(/2025-05-06: No start of business found/).to_stderr.and output(/2025-05-07/).to_stdout
      expect(result.map(&:last)).to eq(["No start of business found", nil, nil])
    end
  end

  describe ".parse_date" do
    it "reads yesterday" do
      expect(described_class.parse_date("yesterday")).to eq(Date.today - 1)
    end
  end
end
