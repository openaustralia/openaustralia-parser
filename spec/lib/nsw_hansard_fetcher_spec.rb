# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "webmock/rspec"
require "nsw_hansard_fetcher"

RSpec.describe NswHansardFetcher do
  subject(:fetcher) do
    described_class.new(output_dir: output_dir, delay: 0, logger: Logger.new(nil), sleeper: ->(seconds) { waits << seconds })
  end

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

  def base
    "https://api.parliament.nsw.gov.au/api/hansard/search"
  end

  def assembly_day
    File.join(output_dir, "orig", "nsw_legislative_assembly_debates", "2026-03-05")
  end

  def council_day
    File.join(output_dir, "orig", "nsw_legislative_council_debates", "2026-03-05")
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

  describe "#fetch" do
    context "with a range holding one sitting date" do
      let!(:result) { fetcher.fetch(Date.new(2026, 3, 1), Date.new(2026, 3, 31)) }

      it "counts the chamber days it fetched" do
        expect(result).to eq(fetched: 2, skipped: 0)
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
    end

    context "when the same range is fetched again" do
      before { fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5)) }

      it "skips days that are saved and unchanged" do
        expect(fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))).to eq(fetched: 0, skipped: 2)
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

      it "fetches that chamber day again" do
        expect(fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))).to eq(fetched: 1, skipped: 1)
      end

      it "replaces the saved fragments" do
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>corrected</hansard>")
      end
    end

    context "when an earlier run stopped part way through a day" do
      before do
        FileUtils.mkdir_p(File.join(assembly_day, "fragments"))
        File.write(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"), "<hansard>saved earlier</hansard>")
        fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
      end

      it "keeps the fragments it already has" do
        expect(File.read(File.join(assembly_day, "fragments", "HANSARD-1-11.xml"))).to eq("<hansard>saved earlier</hansard>")
      end

      it "fetches the missing ones" do
        expect(File).to exist(File.join(assembly_day, "fragments", "HANSARD-1-12.xml"))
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

    context "when the API says a document is unknown" do
      before { stub_request(:get, "#{base}/daily/fragment/HANSARD-1-12").to_return(status: 400) }

      it "stops without trying again" do
        expect { fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5)) }.to raise_error(described_class::Error, /400/)
      end

      it "does not mark the day complete" do
        begin
          fetcher.fetch(Date.new(2026, 3, 5), Date.new(2026, 3, 5))
        rescue described_class::Error
          nil
        end
        expect(File).not_to exist(File.join(assembly_day, "event.json"))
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
  end
end
