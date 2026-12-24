# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "wa_hansard_fetcher"

RSpec.describe WaHansardFetcher do
  subject(:fetcher) { new_fetcher }

  let(:output_dir) { Dir.mktmpdir }
  let(:waits) { [] }
  let(:answers) { {} }
  let(:requests) { [] }
  let(:client) do
    double = Object.new
    asked = requests
    known = answers
    double.define_singleton_method(:get) do |url|
      asked << url
      answer = known.fetch(url) { [404, "<html>Not found</html>"] }
      answer.respond_to?(:call) ? answer.call : answer
    end
    double
  end

  def new_fetcher(refetch: false)
    described_class.new(output_dir: output_dir, client: client, delay: 0, refetch: refetch, logger: Logger.new(nil),
                        sleeper: ->(seconds) { waits << seconds })
  end

  def site
    "https://www.parliament.wa.gov.au/hansard"
  end

  def event(code, name, xml: true)
    { "houseCode" => code, "houseName" => name, "hasPdf" => true, "hasXml" => xml }
  end

  def assembly
    event("lh", "Legislative Assembly")
  end

  def council
    event("uh", "Legislative Council")
  end

  # A fictional day.
  def day_xml(house, date: "2026-11-26", stage: "published")
    <<~XML
      <hansard schemaVersion="4.0">
        <header><date date="#{date}T10:00:00+08:00" /><house>#{house}</house><reviewStage>#{stage}</reviewStage></header>
        <proceeding><name>Business</name><subject><name>Topic</name></subject></proceeding>
      </hansard>
    XML
  end

  def answer_day(code, house, date: "2026-11-26", stage: "published")
    answers["#{site}/daily/#{code}/#{date}/download/dailyxml"] = [200, day_xml(house, date: date, stage: stage)]
  end

  def assembly_day
    File.join(output_dir, "orig", "wa_legislative_assembly_debates", "2026-11-26")
  end

  def council_day
    File.join(output_dir, "orig", "wa_legislative_council_debates", "2026-11-26")
  end

  def fetch_day
    fetcher.fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26))
  end

  before do
    calendar = [
      { "sittingDate" => "2026-11-25T00:00:00", "events" => [assembly] },
      { "sittingDate" => "2026-11-26T00:00:00", "events" => [assembly, council, event("esta", "LA Estimates Committee A")] }
    ]
    answers["#{site}/search/calendar/calendar/2026"] = [200, JSON.generate(calendar)]
    answer_day("lh", "Legislative Assembly")
    answer_day("uh", "Legislative Council")
  end

  after { FileUtils.rm_rf(output_dir) }

  describe "#fetch" do
    it "leaves a scheduled update alone and succeeds after it releases the lock" do
      folder = File.join(output_dir, "state-imports")
      FileUtils.mkdir_p(folder)
      File.open(File.join(folder, "wa.lock"), "a") do |lock|
        lock.flock(File::LOCK_EX)
        expect { fetch_day }.to raise_error(described_class::Error, /Already updating wa/)
        expect(requests).to be_empty
      end
      expect(fetch_day[:fetched]).to eq(2)
    end

    context "with a day not saved yet" do
      it "leaves another writer's staging files alone" do
        staging = File.join(File.dirname(assembly_day), ".2026-11-26.tmp")
        FileUtils.mkdir_p(staging)
        File.write(File.join(staging, "day.xml"), "unrelated")
        fetch_day
        expect(File.read(File.join(staging, "day.xml"))).to eq("unrelated")
        expect(Dir.children(assembly_day).sort).to eq(%w[day.xml event.json])
      end

      it "counts both chambers as fetched" do
        expect(fetch_day).to eq(fetched: 2, skipped: 0, no_xml: 0)
      end

      it "saves the day as the site sent it" do
        fetch_day
        expect(File.read(File.join(assembly_day, "day.xml"))).to eq(day_xml("Legislative Assembly"))
      end

      it "saves the calendar's entry for the chamber, with its date" do
        fetch_day
        expect(JSON.parse(File.read(File.join(council_day, "event.json")))).to eq(council.merge("sittingDate" => "2026-11-26"))
      end

      it "fetches no estimates committee" do
        fetch_day
        expect(requests.grep(/esta/)).to be_empty
      end

      it "fetches no day outside the dates" do
        fetch_day
        expect(requests.grep(/2026-11-25/)).to be_empty
      end
    end

    context "with a day saved in its final form" do
      before { fetch_day }

      it "skips it" do
        expect(fetch_day).to eq(fetched: 0, skipped: 2, no_xml: 0)
      end

      it "recovers published XML after a process stops between renames" do
        File.rename(assembly_day, File.join(File.dirname(assembly_day), ".2026-11-26.old"))
        expect(fetch_day).to eq(fetched: 0, skipped: 2, no_xml: 0)
        expect(File).to exist(File.join(assembly_day, "day.xml"))
      end

      it "refuses to downgrade published XML on a forced refresh" do
        answer_day("lh", "Legislative Assembly", stage: "proof")
        date = Date.new(2026, 11, 26)
        expect { new_fetcher(refetch: true).fetch(date, date) }.to raise_error(described_class::Error, /replace published/)
        expect(File.read(File.join(assembly_day, "day.xml"))).to include("published")
      end

      it "repairs metadata without a sitting date" do
        File.write(File.join(assembly_day, "event.json"), JSON.generate(assembly))
        expect(fetch_day).to eq(fetched: 1, skipped: 1, no_xml: 0)
      end

      it "upgrades a published PDF conversion to parliamentary XML" do
        path = File.join(assembly_day, "event.json")
        File.write(path, JSON.generate(assembly.merge("sourceFormat" => "pdf")))
        File.write(File.join(assembly_day, "day.pdf"), "old")
        expect(fetch_day).to eq(fetched: 1, skipped: 1, no_xml: 0)
        expect(JSON.parse(File.read(path))).not_to have_key("sourceFormat")
        expect(File).not_to exist(File.join(assembly_day, "day.pdf"))
      end

      it "repairs an interrupted save with missing metadata" do
        File.delete(File.join(council_day, "event.json"))
        expect(fetch_day).to eq(fetched: 1, skipped: 1, no_xml: 0)
      end

      it "keeps the original event and XML if installing a replacement fails" do
        previous = Dir.children(assembly_day).to_h { |name| [name, File.read(File.join(assembly_day, name))] }
        allow(File).to receive(:rename).and_call_original
        allow(File).to receive(:rename).with(/\.tmp\z/, assembly_day).and_raise(Errno::EIO)
        expect { new_fetcher(refetch: true).fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26)) }.to raise_error(Errno::EIO)
        expect(Dir.children(assembly_day).to_h { |name| [name, File.read(File.join(assembly_day, name))] }).to eq(previous)
      end

      it "asks for no day again" do
        requests.clear
        fetch_day
        expect(requests.grep(/dailyxml/)).to be_empty
      end
    end

    context "with a day saved in its final form, and refetch set" do
      before { fetch_day }

      it "fetches it again" do
        expect(new_fetcher(refetch: true).fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26)))
          .to eq(fetched: 2, skipped: 0, no_xml: 0)
      end
    end

    context "with a day saved while it was a draft" do
      before do
        answer_day("lh", "Legislative Assembly", stage: "draft")
        fetch_day
        answer_day("lh", "Legislative Assembly")
      end

      it "fetches it again" do
        expect(fetch_day).to eq(fetched: 1, skipped: 1, no_xml: 0)
      end

      it "saves the final form" do
        fetch_day
        expect(File.read(File.join(assembly_day, "day.xml"))).to eq(day_xml("Legislative Assembly"))
      end
    end

    context "with a day that has only a PDF" do
      before do
        calendar = [{ "sittingDate" => "2026-11-26T00:00:00", "events" => [event("lh", "Legislative Assembly", xml: false)] }]
        answers["#{site}/search/calendar/calendar/2026"] = [200, JSON.generate(calendar)]
      end

      it "counts it as having no XML" do
        expect(fetch_day).to eq(fetched: 0, skipped: 0, no_xml: 1)
      end

      it "asks for no XML" do
        fetch_day
        expect(requests.grep(/dailyxml/)).to be_empty
      end
    end

    context "with a day that answers 404" do
      before { answers.delete("#{site}/daily/uh/2026-11-26/download/dailyxml") }

      it "raises an error without trying again" do
        expect { fetch_day }.to raise_error(described_class::Error, /returned 404/)
        expect(waits).to be_empty
      end
    end

    context "with a server error that passes" do
      before do
        tries = 0
        answers["#{site}/daily/lh/2026-11-26/download/dailyxml"] = lambda {
          tries += 1
          tries == 1 ? [503, "busy"] : [200, day_xml("Legislative Assembly")]
        }
      end

      it "tries again after waiting" do
        expect(fetch_day).to eq(fetched: 2, skipped: 0, no_xml: 0)
        expect(waits).to eq([2])
      end
    end

    context "with a browser that fails once" do
      before do
        tries = 0
        answers["#{site}/daily/uh/2026-11-26/download/dailyxml"] = lambda {
          tries += 1
          raise WaChromeClient::Error, "the browser stopped" if tries == 1

          [200, day_xml("Legislative Council")]
        }
      end

      it "tries again" do
        expect(fetch_day).to eq(fetched: 2, skipped: 0, no_xml: 0)
      end
    end

    context "with a day that isn't Hansard" do
      before { answers["#{site}/daily/uh/2026-11-26/download/dailyxml"] = [200, "<html>Hansard Search Results</html>"] }

      it "raises an error and saves none of the day" do
        expect { fetch_day }.to raise_error(described_class::Error, /not Hansard XML/)
        expect(File).not_to exist(council_day)
      end
    end

    context "with a day cut short" do
      before { answers["#{site}/daily/uh/2026-11-26/download/dailyxml"] = [200, day_xml("Legislative Council")[0, 120]] }

      it "raises an error" do
        expect { fetch_day }.to raise_error(described_class::Error, /not Hansard XML/)
      end
    end

    context "with a day that is another chamber's" do
      before { answers["#{site}/daily/uh/2026-11-26/download/dailyxml"] = [200, day_xml("Legislative Assembly")] }

      it "raises an error" do
        expect { fetch_day }.to raise_error(described_class::Error, /gave the Hansard of "Legislative Assembly"/)
      end
    end

    context "with a calendar that isn't what was expected" do
      before { answers["#{site}/search/calendar/calendar/2026"] = [200, '{"message":"error"}'] }

      it "raises an error" do
        expect { fetch_day }.to raise_error(described_class::Error, /calendar for 2026/)
      end
    end
  end
end
