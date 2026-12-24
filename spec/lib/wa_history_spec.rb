# frozen_string_literal: true

require "spec_helper"
require "csv"
require "tmpdir"
require_relative "../../scripts/extract_wa_history"

RSpec.describe WaHistory do
  subject(:archive) { described_class.new(root, client, delay: 0) }

  let(:client) { instance_double(WaChromeClient) }
  let(:root) { Dir.mktmpdir }
  let(:success) { instance_double(Process::Status, success?: true) }
  let(:date) { Date.new(1891, 1, 20) }
  let(:event) { { "houseCode" => "uh", "hasPdf" => true, "houseName" => "Legislative Council" } }

  after { FileUtils.remove_entry(root) }

  it "keeps OCR out of parsed debates and reuses an unchanged source" do
    allow(client).to receive(:get).and_return([200, "%PDF-example"])
    parser = instance_double(WaPdfDay)
    allow(WaPdfDay).to receive(:new).and_return(parser)
    allow(parser).to receive(:extract).and_raise(WaPdfDay::Error, "Bad header")
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args).and_return(["Pages: 2", "", success])
    allow(Open3).to receive(:capture3).with(anything, "pdftoppm", any_args).and_return(["", "", success])
    allow(Open3).to receive(:capture3).with(anything, "tesseract", any_args).and_return(["First", "", success], ["Second", "", success])
    2.times { expect(archive.extract_day(date, event)).to be(true) }
    folder = File.join(root, "uh", date.to_s)
    expect(File.read(File.join(folder, "ocr.txt"))).to eq("First\fSecond")
    expect(File.exist?(File.join(folder, "parsed.xml"))).to be(false)
    expect(client).to have_received(:get).once
    expect(Open3).to have_received(:capture3).with(anything, "tesseract", any_args).twice
  end

  it "sends a final scanned page to OCR without publishing a partial day" do
    allow(client).to receive(:get).and_return([200, "%PDF-example"])
    allow(Open3).to receive(:capture3).with("pdftoppm", any_args).and_return(["P5\n1 1\n255\n\x00".b, "", success])
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args).and_return(["Pages: 2", "", success])
    allow(Open3).to receive(:capture3).with("pdftotext", any_args).and_return(["LEGISLATIVE COUNCIL\n20 January 1891\nQuestion put and passed.\f\f", "", success])
    allow(Open3).to receive(:capture3).with(anything, "pdftoppm", any_args).and_return(["", "", success])
    allow(Open3).to receive(:capture3).with(anything, "tesseract", any_args).and_return(["First", "", success], ["Last", "", success])
    folder = File.join(root, "uh", date.to_s)
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, "parsed.xml"), "previous partial day")
    expect(archive.extract_day(date, event)).to be(true)
    expect(File.read(File.join(folder, "ocr.txt"))).to eq("First\fLast")
    expect(File).not_to exist(File.join(folder, "parsed.xml"))
    expect(JSON.parse(File.read(File.join(folder, "source.json")))["format"]).to eq("ocr-review")
  end

  it "uses the published XML for 23 May 2024 and skips Assembly supplements" do
    assembly = event.merge("houseCode" => "lh", "houseName" => "Legislative Assembly")
    xml = '<hansard><header><date date="2024-05-23"/><house>Legislative Assembly</house></header></hansard>'
    allow(client).to receive(:get).with(%r{daily/lh/2024-05-23/download/dailyxml$}, binary: true).and_return([200, xml])
    expect(archive.extract_day(Date.new(2023, 5, 25), assembly)).to be(true)
    expect(archive.extract_day(Date.new(2024, 5, 23), assembly)).to be(true)
    expect(Dir.children(File.join(root, "lh"))).to eq(["2024-05-23"])
    expect(File.read(File.join(root, "lh/2024-05-23/day.xml"))).to eq(xml)
  end

  it "rejects an entirely blank OCR result and retries cached blank text" do
    allow(client).to receive(:get).and_return([200, "%PDF-example"])
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args).and_return(["Pages: 1", "", success])
    allow(Open3).to receive(:capture3).with(anything, "pdftoppm", any_args).and_return(["", "", success])
    allow(Open3).to receive(:capture3).with(anything, "tesseract", any_args).and_return(["", "", success], ["Recovered", "", success])
    forced = described_class.new(root, client, delay: 0, ocr: true)
    expect(forced.extract_day(date, event)).to be(false)
    folder = File.join(root, "uh", date.to_s)
    expect(File.exist?(File.join(folder, "source.json"))).to be(false)
    File.write(File.join(folder, "ocr.txt"), "\f")
    File.write(File.join(folder, "source.json"), JSON.generate(format: "ocr-review", sha256: Digest::SHA256.hexdigest("%PDF-example")))
    allow(Open3).to receive(:capture3).with("pdftotext", any_args).and_return(["", "", success])
    expect(archive.extract_day(date, event)).to be(true)
    expect(File.read(File.join(folder, "ocr.txt"))).to eq("Recovered")
  end

  it "reports an absent volume and extracts the other years in the index" do
    html = '<a href="/Parliament/Library/Minutes1832to1870.nsf/vwMainBackground/1832/$File/a.pdf">1832</a>'
    allow(client).to receive(:get).and_return([200, html], [200, "%PDF-1.4"])
    allow(Open3).to receive(:capture3).with(anything, "pdftotext", any_args).and_return(["Minutes", "", success])
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args).and_return(["Pages: 1", "", success])
    expect(archive.minutes(1832..1833)).to eq(1)
    expect(File.read(File.join(root, "minutes/1832/minutes.txt"))).to eq("Minutes")
  end

  it "prefers a published PDF over a placeholder for the same chamber and date" do
    calendar = [{ "sittingDate" => date.to_s, "events" => [event.merge("hasPdf" => false), event] }]
    allow(client).to receive(:get).and_return([200, JSON.generate(calendar)], [200, "%PDF-example"])
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args).and_return(["Pages: 1", "", success])
    allow(WaPdfDay).to receive(:new).and_return(instance_double(WaPdfDay, extract: "<hansard/>"))
    expect(archive.extract(date..date)).to eq(0)
    expect(File.read(File.join(root, "uh", date.to_s, "day.pdf"))).to eq("%PDF-example")
  end

  it "retains an unreadable cached PDF until a valid replacement arrives" do
    path = File.join(root, "uh", date.to_s, "day.pdf")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "%PDF-broken")
    allow(client).to receive(:get).and_return([503, ""], [200, "%PDF-fixed"])
    allow(Open3).to receive(:capture3).with(anything, "pdfinfo", any_args)
                                      .and_return(["", "", success], ["", "", success], ["Pages: 1", "", success])
    allow(WaPdfDay).to receive(:new).and_return(instance_double(WaPdfDay, extract: "<hansard/>"))
    expect(archive.extract_day(date, event)).to be(false)
    expect(File.read(path)).to eq("%PDF-broken")
    expect(archive.extract_day(date, event)).to be(true)
    expect(File.read(path)).to eq("%PDF-fixed")
    expect(File.read(Dir["#{path}.*.invalid"].first)).to eq("%PDF-broken")
  end

  it "rejects invalid responses before caching them" do
    allow(client).to receive(:get).and_return([200, "<html>Unavailable</html>"])
    expect(archive.extract_day(date, event)).to be(false)
    expect(Dir.children(root)).to be_empty
  end

  it "separates the 1832 appointments from the first and subsequent oaths" do
    founding = CSV.read("data/wa/members.csv", headers: true).select { |row| row["date of election"] == "7.2.1832" }
    expect(founding.size).to eq(5)
    rolls = CSV.read("data/wa/swearing-in.csv", headers: true)
    first = rolls.find { |row| row["date"] == "7.2.1832" }
    expect(first["member ids"].split).to match_array(%w[8900012 8900022 8900032 8900052])
    expect(rolls.find { |row| row["date"] == "9.6.1832" }["member ids"]).to eq("8900042")
  end
end
