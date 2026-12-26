# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../tas-biographies"
require "tmpdir"

RSpec.describe TasBiographies do
  describe TasBiographies::CurrentPhotos do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:root) { Dir.mktmpdir }
    let(:data) { File.join(root, "data") }
    let(:cache) { File.join(root, "cache") }
    let(:output_dir) { File.join(root, "output") }
    let(:input) { File.join(root, "export.jsonl") }
    let(:site) { "https://www.parliament.tas.gov.au/house-of-assembly/currentmembers" }
    let(:photo_url) { "https://www.parliament.tas.gov.au/__data/assets/image/1/portrait.png" }
    let(:image) do
      portrait = Magick::Image.new(10, 10) { |options| options.background_color = "transparent" }
      portrait.format = "PNG"
      Base64.strict_encode64(portrait.to_blob)
    end

    def index
      { type: "current-index", url: site, html: <<~HTML }
        <main>
          <a href="#{site}/example">Alex Example</a>
          <a href="#{site}/linked">The Honourable Pat Linked</a>
        </main>
      HTML
    end

    def profile(slug, heading, electorate)
      { type: "current-profile", url: "#{site}/#{slug}",
        photo: { url: photo_url, data: "data:image/png;base64,#{image}" }, html: <<~HTML }
          <main><h1>#{heading}</h1>
            <img src="#{photo_url}">
            <a href="https://www.tec.tas.gov.au/house-of-assembly/Divisions.html##{electorate}">#{electorate}</a>
          </main>
        HTML
    end

    def export(records)
      File.write(input, "#{records.map { |record| JSON.generate(record) }.join("\n")}\n")
    end

    def importer(**)
      described_class.new(cache: cache, data: data, output: output_dir, input: input, **)
    end

    before do
      FileUtils.mkdir_p(File.join(data, "tas"))
      File.write(File.join(data, "tas/people.csv"), "tas id,first name,last name,source\n1,Alex,Example,existing\n")
      File.write(File.join(data, "tas/members.csv"), <<~CSV)
        tas id,name,chamber,electorate,date ceased to be a member
        1,Alex Example,House of Assembly,Braddon,
        2,Pat Linked,House of Assembly,Franklin,
      CSV
      File.write(File.join(data, "person-links.csv"), "person id,state,state id,name\n123,TAS,2,Pat Linked\n")
    end

    after { FileUtils.remove_entry(root) }

    it "stages matched colour portraits and records their sources without changing biographies" do
      export([index, profile("example", "Alex Francis Example MP", "Braddon"),
              profile("linked", "The Honourable Patricia (Pat) Linked MP", "Franklin")])
      people_before = File.binread(File.join(data, "tas/people.csv"))
      expect { importer.run }.to output(/Matched 2 people, staged 2 photos; 0 need review/).to_stdout
      expect(File.binread(File.join(data, "tas/people.csv"))).to eq(people_before)
      manifest = CSV.read(File.join(output_dir, "manifest.csv"), headers: true)
      expect(manifest.map(&:to_h)).to include(
        a_hash_including("person id" => "123", "profile source" => "#{site}/linked",
                         "photo source" => photo_url, "linked" => "yes", "status" => "staged")
      )
      %w[mps mpsL mpsXL].zip([[44, 59], [88, 118], [150, 200]]).each do |size, dimensions|
        result = Magick::Image.read(File.join(output_dir, size, "123.jpg")).first
        expect([result.columns, result.rows]).to eq(dimensions)
        expect(result.pixel_color(0, 0).red).to eq(Magick::QuantumRange)
      end
    end

    it "preserves existing photos unless replacement is explicitly requested" do
      export([index, profile("linked", "Pat Linked MP", "Franklin")])
      FileUtils.mkdir_p(File.join(output_dir, "mps"))
      File.write(File.join(output_dir, "mps/123.jpg"), "existing")
      expect { importer(ids: ["2"]).run }.to output(/staged 0 photos/).to_stdout
      expect(File.binread(File.join(output_dir, "mps/123.jpg"))).to eq("existing")
      expect { importer(ids: ["2"], replace_photos: true).run }.to output(/staged 1 photos/).to_stdout
      expect(Magick::Image.ping(File.join(output_dir, "mps/123.jpg")).first.format).to eq("JPEG")
      expect(File).to exist(File.join(output_dir, "mpsXL/123.jpg"))
    end

    it "does not mix a partial existing photo set with new colour sizes" do
      export([index, profile("example", "Alex Example MP", "Braddon")])
      FileUtils.mkdir_p(File.join(output_dir, "mps"))
      File.write(File.join(output_dir, "mps/9000001.jpg"), "existing")
      expect { importer(ids: ["1"]).run }.to output(/staged 0 photos/).to_stdout
      expect(File).not_to exist(File.join(output_dir, "mpsXL/9000001.jpg"))
    end

    it "reports mismatched names and electorates instead of assigning photos" do
      export([index, profile("example", "Other Example MP", "Braddon"),
              profile("linked", "Pat Linked MP", "Bass")])
      expect { importer.run }.to output(/Matched 0 people, staged 0 photos; 2 need review/).to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include(
        "current profile name differs from index", "current profile electorate differs from local data"
      )
      expect(Dir.glob(File.join(output_dir, "mps", "*.jpg"))).to be_empty
    end

    it "reports interrupted downloads and missing cached profiles" do
      pending = profile("example", "Alex Example MP", "Braddon").merge(photo: nil, photo_pending: true)
      export([index, pending])
      expect { importer.run }.to output(/0 photos; 2 need review/).to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include(
        "photo download incomplete", "current profile is not cached"
      )
    end

    it "keeps a saved photo when a repeat download is interrupted" do
      complete = profile("example", "Alex Example MP", "Braddon")
      export([index, complete, complete.merge(photo: nil, photo_pending: true)])
      expect { importer(ids: ["1"]).run }.to output(/staged 1 photos/).to_stdout
    end

    it "refuses to replace an alternative image format" do
      export([index, profile("example", "Alex Example MP", "Braddon")])
      FileUtils.mkdir_p(File.join(output_dir, "mps"))
      File.write(File.join(output_dir, "mps/9000001.png"), "existing")
      expect { importer(ids: ["1"], replace_photos: true).run }.to raise_error(ArgumentError, /Alternate photo format/)
    end

    it "refuses to stage when current members share a person ID" do
      File.write(File.join(data, "person-links.csv"),
                 "person id,state,state id,name\n123,TAS,1,Alex Example\n123,TAS,2,Pat Linked\n")
      export([index, profile("example", "Alex Example MP", "Braddon")])
      expect { importer.run }.to raise_error(ArgumentError, /duplicate person IDs/)
      expect(Dir.glob(File.join(output_dir, "mps", "*.jpg"))).to be_empty
    end

    it "rejects a photo whose URL does not match the member page" do
      wrong = profile("example", "Alex Example MP", "Braddon").merge(
        photo: { url: "https://www.parliament.tas.gov.au/__data/assets/image/1/other.png", data: "data:image/png;base64,#{image}" }
      )
      export([index, wrong])
      expect { importer(ids: ["1"]).run }.to output(/0 photos; 1 need review/).to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include("image differs from downloaded photo")
    end
  end

  context "with historical biographies" do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:root) { Dir.mktmpdir }
    let(:data) { File.join(root, "data") }
    let(:cache) { File.join(root, "cache") }
    let(:output_dir) { File.join(root, "output") }
    let(:input) { File.join(root, "export.jsonl") }
    let(:site) { "https://www.parliament.tas.gov.au/visit-and-learn/historyindex/members/" }
    let(:image) { Base64.strict_encode64(File.binread(File.expand_path("../fixtures/images/JohnCurtin-150w.jpg", __dir__))) }

    def export(records)
      File.write(input, "#{records.map { |record| JSON.generate(record) }.join("\n")}\n")
    end

    def run(input_path = input)
      described_class.new(cache: cache, data: data, output: output_dir, input: input_path).run
    end

    def index
      { type: "index", url: "#{site}e", html: <<~HTML }
        <main>
          <a href="#{site}example">EXAMPLE, Alex</a>
          <a href="#{site}duplicate">DUPLICATE, Sam</a>
          <a href="#{site}linked">LINKED, Pat</a>
        </main>
      HTML
    end

    def profile(slug, surname, given, extra = "", photo: nil)
      { type: "profile", url: "#{site}#{slug}", photo: photo, html: <<~HTML }
        <main><p><strong>Surname:</strong> #{surname}</p>
        <p><strong>Given Names:</strong> #{given}</p>#{extra}</main>
      HTML
    end

    before do
      FileUtils.mkdir_p(File.join(data, "tas"))
      File.write(File.join(data, "tas/people.csv"),
                 "tas id,title,first name,last name,dob\n1,,Alex,Example,\n2,,Sam,Duplicate,\n" \
                 "3,,Sam,Duplicate,\n4,,Pat,Linked,1900-01-02\n")
      File.write(File.join(data, "person-links.csv"), "person id,state,state id,name\n123,TAS,4,Pat Linked\n")
    end

    after { FileUtils.remove_entry(root) }

    it "updates matched fields, stages photos and reuses the cached pages" do
      photo = { url: "https://www.parliament.tas.gov.au/__data/assets/image/1/example.jpg", data: "data:image/jpeg;base64,#{image}" }
      extra = "<p><strong>Date and Place of Birth:</strong> 3 February 1901 - Hobart</p>" \
              "<p><strong>Date of Death:</strong> 5 June 1970</p>" \
              "<p><strong>Positions Held:</strong> Minister</p><p><strong>Positions Held:</strong> Speaker</p>"
      export([index, profile("example", "EXAMPLE", "Alex", extra, photo: photo)])
      expect { run }.to output(/Matched 1 people, staged 1 photos/).to_stdout
      rows = CSV.read(File.join(data, "tas/people.csv"), headers: true)
      expect(rows[0].to_h).to include(
        "dob" => "1901-02-03", "date of death" => "1970-06-05",
        "positions held" => "Minister | Speaker", "source" => "#{site}example"
      )
      expect(%w[mps mpsL mpsXL].map { |size| Magick::Image.ping(File.join(output_dir, size, "9000001.jpg")).first.then { |i| [i.columns, i.rows] } })
        .to eq([[44, 59], [88, 118], [150, 200]])
      expect(CSV.read(File.join(output_dir, "review.csv"), headers: true).map { |row| row["tas id"] }).to include("2", "3")
      expect { run(nil) }.to output(/staged 0 photos/).to_stdout
    end

    it "does not overwrite a conflicting date or assign its photo" do
      extra = "<p><strong>Date and Place of Birth:</strong> 4 February 1901</p>"
      export([index, profile("linked", "LINKED", "Pat", extra)])
      expect { run }.to output.to_stdout
      rows = CSV.read(File.join(data, "tas/people.csv"), headers: true)
      expect(rows[3]["dob"]).to eq("1900-01-02")
      expect(rows[3]["source"]).to be_nil
      expect(File.read(File.join(output_dir, "review.csv"))).to include("conflicting dob")
    end

    it "keeps an existing linked person's photo" do
      photo = { url: "https://www.parliament.tas.gov.au/__data/assets/image/1/example.jpg", data: "data:image/jpeg;base64,#{image}" }
      FileUtils.mkdir_p(File.join(output_dir, "mps"))
      File.write(File.join(output_dir, "mps/123.jpg"), "existing")
      export([index, profile("linked", "LINKED", "Pat", "", photo: photo)])
      expect { run }.to output.to_stdout
      expect(File.read(File.join(output_dir, "mps/123.jpg"))).to eq("existing")
      expect(File).not_to exist(File.join(output_dir, "mpsXL/123.jpg"))
    end

    it "reports an invalid date without blocking another biography" do
      invalid = "<p><strong>Date and Place of Birth:</strong> 2 Febuary 1904</p>"
      export([index, profile("example", "EXAMPLE", "Alex", invalid), profile("linked", "LINKED", "Pat")])
      expect { run }.to output(/Matched 1 people/).to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include("invalid date: 2 Febuary 1904")
      rows = CSV.read(File.join(data, "tas/people.csv"), headers: true)
      expect(rows[3]["source"]).to eq("#{site}linked")
    end

    it "limits updates to selected Tasmania IDs" do
      export([index, profile("example", "EXAMPLE", "Alex"), profile("linked", "LINKED", "Pat")])
      importer = described_class.new(cache: cache, data: data, output: output_dir, input: input, ids: ["1"])
      expect { importer.run }.to output(/Matched 1 people/).to_stdout
      rows = CSV.read(File.join(data, "tas/people.csv"), headers: true)
      expect(rows[0]["source"]).to eq("#{site}example")
      expect(rows[3]["source"]).to be_nil
    end

    it "accepts additional given names in a biography but not a different first name" do
      export([index, profile("example", "EXAMPLE", "Alex Francis"), profile("linked", "LINKED", "Patricia")])
      expect { run }.to output(/Matched 1 people/).to_stdout
      rows = CSV.read(File.join(data, "tas/people.csv"), headers: true)
      expect(rows[0]["source"]).to eq("#{site}example")
      expect(rows[3]["source"]).to be_nil
    end

    it "matches a unique name when the index includes a middle name" do
      extended = index.merge(html: index[:html].sub("EXAMPLE, Alex", "EXAMPLE, Alex Francis"))
      export([extended, profile("example", "EXAMPLE", "Alex Francis")])
      expect { run }.to output(/Matched 1 people/).to_stdout
      expect(CSV.read(File.join(data, "tas/people.csv"), headers: true)[0]["source"]).to eq("#{site}example")
    end

    it "does not guess when a longer index name matches two people" do
      File.open(File.join(data, "tas/people.csv"), "a") { |file| file.puts "5,,Alex Francis,Example" }
      extended = index.merge(html: index[:html].sub("EXAMPLE, Alex", "EXAMPLE, Alex Francis"))
      export([extended, profile("example", "EXAMPLE", "Alex Francis")])
      expect { run }.to output(/Matched 0 people/).to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include("name is missing or ambiguous")
    end

    it "reports an interrupted photo download" do
      pending = profile("example", "EXAMPLE", "Alex").merge(photo_pending: true)
      export([index, pending])
      expect { run }.to output.to_stdout
      expect(File.read(File.join(output_dir, "review.csv"))).to include("photo download incomplete")
    end

    it "rejects an export with an external URL" do
      export([{ type: "index", url: "https://example.com/visit-and-learn/historyindex/members/a", html: "" }])
      expect { run }.to raise_error(ArgumentError, /Unexpected URL/)
    end
  end
end
