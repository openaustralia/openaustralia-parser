# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "state_backfill"
require "wa_state_listings"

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
end
