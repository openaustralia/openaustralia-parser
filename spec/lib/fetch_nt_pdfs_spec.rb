# frozen_string_literal: true

require "webmock/rspec"
require "tmpdir"
require_relative "../../fetch-nt-pdfs"

RSpec.describe FetchNtPdfs do
  let(:directory) { Dir.mktmpdir }
  let(:fetcher) { described_class.new(output_dir: directory, delay: 0) }
  let(:record) do
    { "handle" => handle, "title" => "Draft Daily Hansard - Day 1 - 13 October 2026",
      "modified" => "2026-10-14", "bitstreamuuid" => "sample", "pdfpath" => "ts/sample/draft hansard.pdf",
      "metadata" => JSON.generate("Date" => ["2026-10-13"], "Collection" => ["15th Assembly 2024 -"],
                                  "License" => [described_class::LICENCE], "Use" => ["CC BY 4.0"],
                                  "Copyright owner" => ["Legislative Assembly of the Northern Territory"]) }
  end
  let(:listing) { { "success" => true, "total" => 1, "results" => [{ "handle" => handle, "haspdfdocument" => true }] } }
  let(:pdf_url) { "#{described_class::STORAGE}ts/sample/draft%20hansard.pdf" }

  def handle
    "https://hdl.handle.net/10070/123456"
  end

  before do
    stub_request(:post, "#{described_class::SITE}/api/search")
      .with(body: JSON.generate(search: { collection: [described_class::COLLECTION] }, limit: false))
      .to_return(body: JSON.generate(listing))
    stub_request(:get, "#{described_class::SITE}/api/full_record")
      .with(query: { handle: "10070/123456" })
      .to_return(body: JSON.generate("success" => true, "results" => [record]))
    stub_request(:get, "#{described_class::LICENCE}legalcode.txt").to_return(body: "CC BY 4.0 terms")
    stub_request(:get, pdf_url).to_return(body: "%PDF-1.7\nsample")
  end

  after { FileUtils.remove_entry(directory) }

  it "saves the PDF, original metadata, licence and attribution with a manifest" do
    manifest = fetcher.fetch
    expect(File.binread(File.join(directory, "123456.pdf"))).to eq("%PDF-1.7\nsample")
    expect(JSON.parse(File.read(File.join(directory, "123456.json")))).to eq(record)
    expect(File.read(File.join(directory, "LICENSE-CC-BY-4.0.txt"))).to eq("CC BY 4.0 terms")
    expect(File.read(File.join(directory, "123456.citation.txt")))
      .to include("Library & Archives NT. (2026). Draft Daily Hansard", handle, described_class::LICENCE)
    expect(manifest.first).to include(filename: "123456.pdf", licence: described_class::LICENCE)
  end

  it "saves files that Apache can read" do
    fetcher.fetch
    modes = Dir.glob(File.join(directory, "*")).map { |path| File.stat(path).mode & 0o777 }
    expect(modes).to all(eq(0o644))
  end

  describe ".parse_args" do
    it "saves into orig/nt_pdfs under the configured xml_path by default" do
      config = instance_double(Configuration, xml_path: "/example/pwdata")
      expect(described_class.parse_args([], config: config)).to include(output_dir: "/example/pwdata/orig/nt_pdfs")
    end

    it "saves into orig/nt_pdfs under --output-dir when given" do
      expect(described_class.parse_args(["--output-dir=/example/other"])).to include(output_dir: "/example/other/orig/nt_pdfs")
    end

    it "refuses a bare folder, which it used to take" do
      expect { described_class.parse_args(["/example/other"]) }.to raise_error(SystemExit).and output(/Usage/).to_stderr
    end
  end

  it "checks metadata but does not download an unchanged PDF twice" do
    2.times { fetcher.fetch }
    expect(a_request(:get, pdf_url)).to have_been_made.once
  end

  it "downloads a replacement when the record changes" do
    fetcher.fetch
    record["modified"] = "2026-10-15"
    stub_request(:get, "#{described_class::SITE}/api/full_record")
      .with(query: { handle: "10070/123456" })
      .to_return(body: JSON.generate("success" => true, "results" => [record]))
    fetcher.fetch
    expect(a_request(:get, pdf_url)).to have_been_made.twice
  end

  it "refuses incomplete listings" do
    listing["total"] = 2
    stub_request(:post, "#{described_class::SITE}/api/search").to_return(body: JSON.generate(listing))
    expect { fetcher.fetch }.to raise_error(described_class::Error, /incomplete/)
  end

  it "does not save an error page as a PDF" do
    stub_request(:get, pdf_url).to_return(body: "<html>Access denied</html>")
    expect { fetcher.fetch }.to raise_error(described_class::Error, /Not a PDF/)
    expect(File.exist?(File.join(directory, "123456.pdf"))).to be false
  end

  it "requires review rather than assuming every record has the same licence" do
    metadata = JSON.parse(record["metadata"])
    metadata["License"] = ["https://example.org/restricted"]
    record["metadata"] = JSON.generate(metadata)
    stub_request(:get, "#{described_class::SITE}/api/full_record")
      .with(query: { handle: "10070/123456" })
      .to_return(body: JSON.generate("success" => true, "results" => [record]))
    expect { fetcher.fetch }.to raise_error(described_class::Error, /Review the licence/)
  end

  it "recognises an explicit CC BY 4.0 label when the source omits the licence URL" do
    metadata = JSON.parse(record["metadata"])
    metadata.delete("License")
    metadata["Use"] = ["Attribution International 4.0 (CC BY 4.0)"]
    record["metadata"] = JSON.generate(metadata)
    stub_request(:get, "#{described_class::SITE}/api/full_record")
      .with(query: { handle: "10070/123456" })
      .to_return(body: JSON.generate("success" => true, "results" => [record]))
    fetcher.fetch
    expect(File.read(File.join(directory, "123456.citation.txt")))
      .to include("canonical URL for the record's explicit CC BY 4.0 label", described_class::LICENCE)
    expect(JSON.parse(File.read(File.join(directory, "123456.json")))).to eq(record)
  end

  it "uses a year-only source date for an index citation" do
    metadata = JSON.parse(record["metadata"])
    metadata["Date"] = ["2025"]
    record["metadata"] = JSON.generate(metadata)
    stub_request(:get, "#{described_class::SITE}/api/full_record")
      .with(query: { handle: "10070/123456" })
      .to_return(body: JSON.generate("success" => true, "results" => [record]))
    fetcher.fetch
    expect(File.read(File.join(directory, "123456.citation.txt"))).to include("Library & Archives NT. (2025).")
  end
end
