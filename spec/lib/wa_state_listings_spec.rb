# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "state_backfill"
require_relative "../../adapters/wa_state_listings"

RSpec.describe WaStateListings do
  subject(:source) { described_class.new(output_dir: root, client: client, delay: 0, refetch: true, logger: Logger.new(nil)) }

  let(:root) { Dir.mktmpdir }
  let(:client) { instance_double(WaChromeClient) }
  let(:inventory) { { "assembly" => {}, "council" => {} } }
  let(:loads) { [] }
  let(:event) { { "houseCode" => "uh", "houseName" => "Legislative Council", "hasXml" => false, "hasPdf" => true } }

  def plan
    StateBackfill.new(root: root, inventory: inventory, load_day: lambda { |path, _day|
      loads << path
      3
    })
  end

  before do
    allow(Open3).to receive(:capture3).with("pdftotext", "-enc", "UTF-8", "-", "-", stdin_data: "%PDF-1.6")
                                      .and_return(["LEGISLATIVE COUNCIL\n6 August 1874\n\nQuestion put and passed.", "", double(success?: true)])
  end

  after { FileUtils.remove_entry(root) }

  it "keeps published parliamentary XML when only the offline PDF is available" do
    directory = File.join(root, "orig", "wa_legislative_council_debates", "2026-11-26")
    FileUtils.mkdir_p(directory)
    File.write(File.join(directory, "event.json"), JSON.generate(event.merge("sittingDate" => "2026-11-26", "hasXml" => true)))
    File.write(File.join(directory, "day.xml"), <<~XML)
      <hansard><header><date date="2026-11-26"/><house>Legislative Council</house><reviewStage>published</reviewStage></header></hansard>
    XML
    File.write(File.join(root, "20261126_Council.pdf"), "%PDF-1.6")
    2.times do
      job = plan
      source.offer_archive(job, root)
      expect { expect(job.run).to eq(0) }.to output.to_stdout
      inventory["council"]["2026-11-26"] = { "status" => "final", "count" => 3 }
    end
    expect(loads).to eq([directory])
    expect(File).not_to exist(File.join(directory, "day.pdf"))
  end

  it "fetches the old archive as binary only once after a successful load" do
    calendar = [{ "sittingDate" => "1874-08-06", "events" => [event] }]
    allow(client).to receive(:get).with(%r{calendar/1874$}).and_return([200, JSON.generate(calendar)])
    allow(client).to receive(:get).with(%r{daily/uh/1874-08-06$}, binary: true).and_return([200, "%PDF-1.6"])
    2.times do
      job = plan
      source.offer_year(job, 1874)
      expect { expect(job.run).to eq(0) }.to output.to_stdout
      inventory["council"]["1874-08-06"] = { "status" => "final", "count" => 3 }
    end
    expect(client).to have_received(:get).with(%r{daily/uh/1874-08-06$}, binary: true).once
    expect(loads.size).to eq(1)
    expect(File.read(File.join(loads.first, "day.pdf"))).to eq("%PDF-1.6")
  end

  it "also offers PDF-only days after the XML service started" do
    calendar = [{ "sittingDate" => "2024-02-01", "events" => [event] }]
    allow(client).to receive(:get).with(%r{calendar/2024$}).and_return([200, JSON.generate(calendar)])
    job = StateBackfill.new(root: root, inventory: inventory, load_day: nil, dry_run: true)
    source.offer_year(job, 2024)
    expect { job.run }.to output(%r{wa_legislative_council_debates/2024-02-01}).to_stdout
  end

  it "discovers full days from session filenames but ignores individual extracts" do
    File.write(File.join(root, "A38 S1 20100223 All.pdf"), "%PDF-1.6")
    File.write(File.join(root, "C38 S1 20100323 p919c-922a.pdf"), "%PDF-1.6")
    job = StateBackfill.new(root: root, inventory: inventory, load_day: nil, dry_run: true)
    source.offer_archive(job, root)
    expect { job.run }.to output(%r{1 chamber days pending.*wa_legislative_assembly_debates/2010-02-23}m).to_stdout
  end

  it "imports full days either side of the XML start in one offline run" do
    File.write(File.join(root, "18740806_Council.pdf"), "%PDF-1.6")
    File.write(File.join(root, "20240201_Council.pdf"), "%PDF-1.7")
    allow(Open3).to receive(:capture3).with("pdftotext", "-enc", "UTF-8", "-", "-", stdin_data: "%PDF-1.7")
                                      .and_return(["LEGISLATIVE COUNCIL\n1 February 2024\n\nQuestion put and passed.", "", double(success?: true)])
    job = plan
    source.offer_archive(job, root)
    expect { expect(job.run).to eq(0) }.to output.to_stdout
    expect(loads.map { |path| File.basename(path) }).to contain_exactly("1874-08-06", "2024-02-01")
  end

  it "uses the live PDF consistently when the archive also contains that sitting" do
    File.write(File.join(root, "18740806_Council.pdf"), "%PDF-1.6")
    calendar = [{ "sittingDate" => "1874-08-06", "events" => [event] }]
    allow(client).to receive(:get).with(%r{calendar/1874$}).and_return([200, JSON.generate(calendar)])
    allow(client).to receive(:get).with(%r{daily/uh/1874-08-06$}, binary: true).and_return([200, "%PDF-1.6"])
    3.times do
      job = plan
      source.offer_year(job, 1874)
      source.offer_archive(job, root)
      expect { expect(job.run).to eq(0) }.to output.to_stdout
      inventory["council"]["1874-08-06"] = { "status" => "final", "count" => 3 }
    end
    expect(loads.size).to eq(1)
    expect(client).to have_received(:get).with(%r{daily/uh/1874-08-06$}, binary: true).once
  end

  it "keeps live XML and still offers an archive gap in the other chamber" do
    %w[Council Assembly].each { |house| File.write(File.join(root, "20240201_#{house}.pdf"), "%PDF-1.6") }
    calendar = [{ "sittingDate" => "2024-02-01", "events" => [event, event.merge("hasXml" => true)] }]
    allow(client).to receive(:get).with(%r{calendar/2024$}).and_return([200, JSON.generate(calendar)])
    xml = '<hansard><header><date date="2024-02-01"/><house>Legislative Council</house></header></hansard>'
    allow(client).to receive(:get).with(%r{daily/uh/2024-02-01/download/dailyxml$}).and_return([200, xml])
    allow(Open3).to receive(:capture3).with("pdftotext", "-enc", "UTF-8", "-", "-", stdin_data: "%PDF-1.6")
                                      .and_return(["LEGISLATIVE ASSEMBLY\n1 February 2024\n\nQuestion put and passed.", "", double(success?: true)])
    job = plan
    source.offer_year(job, 2024)
    source.offer_archive(job, root)
    expect { expect(job.run).to eq(0) }.to output.to_stdout
    expect(loads.size).to eq(2)
    expect(File.read(File.join(root, "orig", "wa_legislative_council_debates", "2024-02-01", "day.xml"))).to eq(xml)
  end

  it "imports an offline PDF and rejects duplicate copies" do
    File.write(File.join(root, "18740806_Council.pdf"), "%PDF-1.6")
    job = plan
    source.offer_archive(job, root)
    expect { expect(job.run).to eq(0) }.to output.to_stdout
    expect(loads.size).to eq(1)
    FileUtils.mkdir_p(File.join(root, "second"))
    File.write(File.join(root, "second", "18740806_Council.pdf"), "%PDF-1.6")
    expect { source.offer_archive(plan, root) }.to raise_error(WaHansardFetcher::Error, /Duplicate/)
  end

  it "omits multi-day Assembly supplements without hiding Council sittings" do
    assembly = event.merge("houseCode" => "lh", "houseName" => "Legislative Assembly")
    calendar = [{ "sittingDate" => "2023-05-25", "events" => [assembly, event] }]
    allow(client).to receive(:get).with(%r{calendar/2023$}).and_return([200, JSON.generate(calendar)])
    job = StateBackfill.new(root: root, inventory: inventory, load_day: nil, dry_run: true)
    source.offer_year(job, 2023)
    expect { job.run }.to output(%r{1 chamber days pending.*wa_legislative_council_debates/2023-05-25}m).to_stdout
  end

  it "validates the published Assembly XML when the calendar links the May 2024 supplement" do
    assembly = event.merge("houseCode" => "lh", "houseName" => "Legislative Assembly")
    calendar = [{ "sittingDate" => "2024-05-23", "events" => [assembly] }]
    allow(client).to receive(:get).with(%r{calendar/2024$}).and_return([200, JSON.generate(calendar)])
    xml = '<hansard><header><date date="2024-05-23"/><house>Legislative Assembly</house></header></hansard>'
    allow(client).to receive(:get).with(%r{daily/lh/2024-05-23/download/dailyxml$}).and_return([200, xml])
    job = plan
    source.offer_year(job, 2024)
    job.run
    expect(File.read(File.join(loads.fetch(0), "day.xml"))).to eq(xml)
  end
end
