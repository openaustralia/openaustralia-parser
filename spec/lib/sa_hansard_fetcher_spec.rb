# frozen_string_literal: true

require "spec_helper"
require "state_backfill"
require "tmpdir"
require "sa_hansard_fetcher"

RSpec.describe SaHansardFetcher do
  subject(:fetcher) do
    described_class.new(output_dir: output_dir, client: client, delay: 0, logger: Logger.new(nil),
                        sleeper: ->(seconds) { waits << seconds })
  end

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
      answer = known.fetch(url.sub(/\?.*/, "")) { [404, '{"message":"not found"}'] }
      answer.respond_to?(:call) ? answer.call : answer
    end
    double
  end

  def api
    "https://hansardsearch.parliament.sa.gov.au/api/hansard"
  end

  def event(house_code, date = "2026-11-26")
    { "houseCode" => house_code, "date" => date, "subjectCount" => 99 }
  end

  def toc(*indices)
    subjects = indices.map { |index| { "type" => "subject", "names" => ["Topic #{index}"], "index" => index } }
    JSON.generate("date" => "2026-11-26", "proceedings" => [{ "name" => "Business", "subjects" => subjects }])
  end

  # A fictional subject.
  def subject_xml(index)
    %(<hansard schemaVersion="4.0"><proceeding><subject><name>Topic #{index}</name></subject></proceeding></hansard>)
  end

  def answer_day(house_code, *indices)
    answers["#{api}/#{house_code}/2026-11-26/toc"] = [200, toc(*indices)]
    indices.each { |index| answers["#{api}/#{house_code}/2026-11-26/subject/#{index}"] = [200, subject_xml(index)] }
  end

  def assembly_day
    File.join(output_dir, "orig", "sa_house_of_assembly_debates", "2026-11-26")
  end

  def council_day
    File.join(output_dir, "orig", "sa_legislative_council_debates", "2026-11-26")
  end

  def fetch_day
    fetcher.fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26))
  end

  def counts(**given)
    { fetched: 0, skipped: 0, no_sitting: 0, too_recent: 0 }.merge(given)
  end

  def checked(**given)
    { missing: 0, skipped: 0, no_sitting: 0 }.merge(given)
  end

  def force_fetch_day
    described_class.new(output_dir: output_dir, client: client, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, refetch: :all)
                   .fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26))
  end

  before do
    events = [event("lh"), event("uh"), event("eca"), event("lh", "2026-11-25")]
    answers["#{api}/events/2026"] = [200, JSON.generate("events" => events, "total" => events.size)]
    answer_day("lh", 1, 2)
    answer_day("uh", 1)
  end

  after { FileUtils.rm_rf(output_dir) }

  it "offers both houses to the backfill without fetching unsupported days" do
    loaded = []
    plan = StateBackfill.new(root: output_dir, inventory: { "assembly" => {}, "council" => {} },
                             load_day: lambda { |path, _day|
                               loaded << path
                               3
                             }, limit: 2, today: Date.new(2026, 12, 31))
    fetcher.offer_year(plan, 2026)
    expect { plan.run }.to output(/3 chamber days pending/).to_stdout
    expect(loaded.map { |path| File.basename(File.dirname(path)) }).to contain_exactly("sa_house_of_assembly_debates", "sa_legislative_council_debates")
  end

  it "reloads a corrected final day even when its annual event and database count are unchanged" do
    answers["#{api}/events/2026"] = [200, JSON.generate("events" => [event("lh")])]
    inventory = { "assembly" => {} }
    loads = []
    run = lambda do
      plan = StateBackfill.new(root: output_dir, inventory: inventory, today: Date.new(2026, 12, 31),
                               load_day: lambda { |path, _|
                                 loads << File.read(File.join(path, "toc.json"))
                                 3
                               })
      fetcher.offer_year(plan, 2026)
      expect { plan.run }.to output.to_stdout
    end
    run.call
    inventory["assembly"]["2026-11-26"] = { "status" => "final", "count" => 3 }
    run.call
    answer_day("lh", 1, 3)
    run.call
    expect(loads).to eq([toc(1, 2), toc(1, 3)])
  end

  describe "#fetch" do
    context "with a day not saved yet" do
      it "counts both chambers as fetched" do
        expect(fetch_day).to eq(counts(fetched: 2, skipped: 0))
      end

      it "saves each subject as the API sent it" do
        fetch_day
        expect(File.read(File.join(assembly_day, "subjects", "2.xml"))).to eq(subject_xml(2))
      end

      it "saves the table of contents" do
        fetch_day
        expect(File.read(File.join(council_day, "toc.json"))).to eq(toc(1))
      end

      it "saves the day's event" do
        fetch_day
        expect(JSON.parse(File.read(File.join(assembly_day, "event.json")))).to eq(event("lh"))
      end

      it "asks for each subject as XML" do
        fetch_day
        expect(requests).to include("#{api}/lh/2026-11-26/subject/1?contentType=text%2Fxml&api-version=1.0")
      end

      it "fetches no estimates committee" do
        fetch_day
        expect(requests.grep(/eca/)).to be_empty
      end

      it "fetches no day outside the dates" do
        fetch_day
        expect(requests.grep(/2026-11-25/)).to be_empty
      end

      it "leaves no staging folder behind" do
        fetch_day
        expect(Dir.children(File.dirname(assembly_day))).to eq(["2026-11-26"])
      end
    end

    context "with a day saved" do
      before { fetch_day }

      it "skips it" do
        expect(fetch_day).to eq(counts(fetched: 0, skipped: 2))
      end

      it "skips it even when its contents have changed, as only --force or --proof fetch a saved day again" do
        answer_day("lh", 1, 3)
        expect(fetch_day).to eq(counts(fetched: 0, skipped: 2))
      end

      it "makes no request" do
        requests.clear
        fetch_day
        expect(requests).to be_empty
      end

      it "asks for no subject again" do
        requests.clear
        fetch_day
        expect(requests.grep(/subject/)).to be_empty
      end
    end

    context "with a day whose contents changed, fetched again with --force" do
      before do
        fetch_day
        answer_day("lh", 1, 3)
      end

      it "fetches it again" do
        expect(force_fetch_day).to eq(counts(fetched: 2, skipped: 0))
      end

      it "drops a subject no longer listed" do
        force_fetch_day
        expect(Dir.children(File.join(assembly_day, "subjects")).sort).to eq(%w[1.xml 3.xml])
      end
    end

    context "with a subject that answers 404" do
      before { answers.delete("#{api}/lh/2026-11-26/subject/2") }

      it "raises an error" do
        expect { fetch_day }.to raise_error(SaHansardFetcher::Error, /returned 404/)
      end

      it "doesn't try again" do
        begin
          fetch_day
        rescue SaHansardFetcher::Error
          nil
        end
        expect(waits).to be_empty
      end
    end

    context "with a server error that passes" do
      before do
        tries = 0
        answers["#{api}/lh/2026-11-26/subject/2"] = lambda {
          tries += 1
          tries == 1 ? [503, "busy"] : [200, subject_xml(2)]
        }
      end

      it "tries again" do
        expect(fetch_day).to eq(counts(fetched: 2, skipped: 0))
      end

      it "waits before trying again" do
        fetch_day
        expect(waits).to eq([2])
      end
    end

    context "with a browser that fails once" do
      before do
        tries = 0
        answers["#{api}/uh/2026-11-26/subject/1"] = lambda {
          tries += 1
          raise SaChromeClient::Error, "the browser stopped" if tries == 1

          [200, subject_xml(1)]
        }
      end

      it "tries again" do
        expect(fetch_day).to eq(counts(fetched: 2, skipped: 0))
      end
    end

    context "with a subject that isn't Hansard" do
      before { answers["#{api}/uh/2026-11-26/subject/1"] = [200, "<html>Maintenance</html>"] }

      it "raises an error" do
        expect { fetch_day }.to raise_error(SaHansardFetcher::Error, /not Hansard XML/)
      end

      it "saves none of the day" do
        expect { fetch_day }.to raise_error(SaHansardFetcher::Error)
        expect(File).not_to exist(council_day)
      end
    end

    context "with a changed day whose subject is cut short" do
      before do
        fetch_day
        answer_day("lh", 1, 3)
        answers["#{api}/lh/2026-11-26/subject/3"] = [200, subject_xml(3)[0, 40]]
      end

      it "raises an error" do
        expect { force_fetch_day }.to raise_error(SaHansardFetcher::Error, /not Hansard XML/)
      end

      it "keeps the day saved before" do
        expect { force_fetch_day }.to raise_error(SaHansardFetcher::Error)
        expect(Dir.children(File.join(assembly_day, "subjects")).sort).to eq(%w[1.xml 2.xml])
      end
    end

    context "with contents that list no subjects" do
      before { answers["#{api}/uh/2026-11-26/toc"] = [200, toc] }

      it "raises an error" do
        expect { fetch_day }.to raise_error(SaHansardFetcher::Error, /lists no subjects/)
      end
    end
  end

  describe "#fetch with check" do
    def check_day
      described_class.new(output_dir: output_dir, client: client, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, check: true)
                     .fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26))
    end

    it "counts days not saved yet as missing" do
      expect(check_day).to eq(checked(missing: 2, skipped: 0))
    end

    it "makes no request when nothing is saved" do
      check_day
      expect(requests).to be_empty
    end

    it "counts saved days as present" do
      fetch_day
      expect(check_day).to eq(checked(missing: 0, skipped: 2))
    end

    it "makes no request when days are saved" do
      fetch_day
      requests.clear
      check_day
      expect(requests).to be_empty
    end
  end

  describe "planning" do
    it "asks for a missing day's table of contents only when it fetches that day" do
      fetch_day
      expect(requests.map { |url| url.sub(/\?.*/, "") }.first(3))
        .to eq(["#{api}/events/2026", "#{api}/lh/2026-11-26/toc", "#{api}/lh/2026-11-26/subject/1"])
    end
  end

  describe "#fetch with refetch" do
    def refetch_day(mode)
      described_class.new(output_dir: output_dir, client: client, delay: 0, logger: Logger.new(nil), sleeper: ->(_) {}, refetch: mode)
                     .fetch(Date.new(2026, 11, 26), Date.new(2026, 11, 26))
    end

    def publish(house_code, *indices)
      indices.each do |index|
        answers["#{api}/#{house_code}/2026-11-26/subject/#{index}"] =
          [200, subject_xml(index).sub("<proceeding>", "<reviewStage>published</reviewStage><proceeding>")]
      end
    end

    it "fetches every saved day again when forced" do
      fetch_day
      expect(refetch_day(:all)).to eq(counts(fetched: 2, skipped: 0))
    end

    it "fetches again only the days with a subject not yet published" do
      publish("lh", 1, 2)
      fetch_day
      expect(refetch_day(:proof)).to eq(counts(fetched: 1, skipped: 1))
    end

    it "skips days whose subjects are all published" do
      publish("lh", 1, 2)
      publish("uh", 1)
      fetch_day
      expect(refetch_day(:proof)).to eq(counts(fetched: 0, skipped: 2))
    end
  end
end
