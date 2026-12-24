# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "wa_members_fetcher"

RSpec.describe WaMembersFetcher do
  subject(:fetcher) { described_class.new(cache_dir: directory, client: client, delay: 0, logger: Logger.new(nil)) }

  let(:directory) { Dir.mktmpdir }
  let(:client) { instance_double(WaChromeClient, close: nil) }
  let(:people) { fetcher.fetch.first }

  def fixture(name)
    File.read(File.join(__dir__, "../fixtures/wa", name))
  end

  before do
    allow(client).to receive(:get) do |url|
      body = case url
             when %r{/Photo/} then "photo bytes"
             when /ReadViewEntries/ then fixture("list.xml")
             when /WebCurrentMemb(LA|LC)/ then fixture("#{Regexp.last_match(1).downcase}.html")
             when /WAllMembersFlat2/
               id = url.include?("Example") ? 500010 : 20
               %(<a href="/parliament/library/mphistoricaldata.nsf/viewMemberFMID/#{id}?OpenDocument">Biography</a>)
             else fixture("#{url[%r{/(\d+)\?}, 1]}.html")
             end
      [200, body]
    end
  end

  after { FileUtils.remove_entry(directory) }

  it "keeps the register id, the roster name and the party change across both houses" do
    rows = described_class.member_rows(people.last)
    expect(rows.map { |row| row.values_at(0, 1, 2, 3, 5, 6, 7, 8, 9) }).to eq([
                                                                                [8500012, 500010, "Ada Example", "Legislative Council", nil, "22.5.2021", nil, "11.2.2025", nil],
                                                                                [8500011, 500010, "Ada Example", "Legislative Assembly", "Liberal", "8.3.2025", nil, "24.6.2026", "changed_party"],
                                                                                [8500013, 500010, "Ada Example", "Legislative Assembly", "Independent", "25.6.2026", "changed_party", nil, nil]
                                                                              ])
  end

  it "preserves a gap before a return to the statewide Council" do
    expect(described_class.member_rows(people.first).map { |r| r.values_at(0, 6, 8) })
      .to eq([[8000022, "22.5.2017", "21.5.2021"], [8000023, "22.5.2025", nil]])
  end

  it "ends the former seat the day before a change" do
    expect(described_class.member_rows(people[1]).first[8]).to eq("13.4.1975")
  end

  it "writes all three CSVs and sets both entries with a repeated id aside" do
    described_class.write(directory, *fetcher.fetch)
    expect(CSV.read(File.join(directory, "people.csv"), headers: true)["wa id"]).to eq(%w[20 30 500010])
    expect(CSV.read(File.join(directory, "members.csv"), headers: true).size).to eq(7)
    expect(CSV.read(File.join(directory, "review.csv"), headers: true)["name"]).to eq(["Unclear, Dee", "Duplicate, Eli", "Ada Example", "Bo Sample", "Cy Former"])
  end

  it "refuses to replace a reviewed export" do
    File.write(File.join(directory, "sources.csv"), "member id,supplementary sources")
    expect { described_class.write(directory, [], []) }.to raise_error(WaMembersFetcher::Error, /separate directory/)
  end

  it "uses saved responses on a second run" do
    original = fetcher.fetch
    expect(fetcher.fetch).to eq(original)
    expect(client).to have_received(:get).exactly(8).times
  end

  it "stops when the register returns only its first page" do
    File.write(File.join(directory, "list.xml"), fixture("list.xml").sub('entries="5"', 'entries="6"'))
    expect { fetcher.fetch }.to raise_error(described_class::Error, /Incomplete/)
  end

  it "leaves a former member with no exact end date out" do
    File.write(File.join(directory, "30.html"), fixture("30.html").sub("8 March 1980", "March 1980"))
    expect(people.map(&:id)).to eq([20, 500010])
  end

  it "holds both members for review when an Assembly seat has conflicting dates" do
    page = fixture("30.html").sub("Another Seat", "Exampleton").gsub("1980", "2026")
    File.write(File.join(directory, "30.html"), page)
    expect(people.map(&:id)).to eq([20])
  end

  it "uses the start of a Council term when the election was earlier" do
    page = fixture("20.html").sub("22 May 2017.", "11 March 2017 for the term commencing 22 May 2017.")
    File.write(File.join(directory, "20.html"), page)
    expect(people.first.stints.first.entered).to eq(Date.new(2017, 5, 22))
  end

  context "with a former member's entry" do
    let(:former) { people.find { |person| person.id == 30 } }

    def entry(service, retired:, elected: nil)
      File.write(File.join(directory, "30.html"), <<~HTML)
        <table>
        <tr><td><label for="DateElected">Date first elected</label></td><td>#{elected}</td></tr>
        <tr><td><label for="YearRetired">Year Retired/Resigned</label></td><td>#{retired}</td></tr>
        <tr><td><label for="ParliamentaryService">Service</label></td><td></td><td><ul><li>#{service}</li></ul></td></tr>
        </table>
      HTML
    end

    it "reads an appointed province after redistribution" do
      entry("MLC Lower North Province 22 May 1965 (appointed to province after redistribution)–21 May 1968", retired: "1968")
      expect(former.stints.last.left).to eq(Date.new(1968, 5, 21))
    end

    it "reads the end after an annotated by-election" do
      entry("MLA Forrest 20 May 1939 (by-election following death of Mary (May) Sample)—15 March 1947", retired: "1947")
      expect(former.stints.last.left).to eq(Date.new(1947, 3, 15))
    end

    it "sets aside the register's test entry under a member's number" do
      list = fixture("list.xml").sub('entries="5"', 'entries="6"')
                                .sub("</viewentries>", <<~XML)
                                  <viewentry>
                                    <entrydata columnnumber="0" name="filemakermemberid"><text>30</text></entrydata>
                                    <entrydata columnnumber="1" name="$11"><text>Member, Mr Test</text></entrydata>
                                  </viewentry>
                                  </viewentries>
                                XML
      File.write(File.join(directory, "list.xml"), list)
      expect(former.last_name).to eq("Former")
    end

    it "ends a Council term that ends on election day on the next 21 May" do
      entry("MLC for South Metropolitan Region from 22 May 1997 to 13 March 2021. Did not contest the general " \
            "election of 13 March 2021 (term ended 21 May).", retired: "2021")
      expect(former.stints.last.left).to eq(Date.new(2021, 5, 21))
    end

    it "ends an open Council term on the 21 May after the election it was lost at" do
      entry("MLC for South West Region from 22 May 2009. Re-elected 2013 and 2017 for terms commencing 22 May. " \
            "Did not contest the general election of 13 March 2021.", retired: "2021")
      expect(former.stints.last.left).to eq(Date.new(2021, 5, 21))
    end

    it "ends an open Assembly term at the election it was lost at" do
      entry("MLA Scarborough from 6 September 2008. Re-elected 2013 and 2017. Defeated at the general election of " \
            "13 March 2021 by Someone Else.", retired: "2021")
      expect(former.stints.last.left).to eq(Date.new(2021, 3, 13))
    end

    it "keeps the words about the term out of the region" do
      entry("MLC North Metropolitan Region for a term commencing 22 May 2017. Defeated 13 March 2021 (term " \
            "concluded 21 May)", retired: "2021")
      expect(former.stints.last.seat).to eq("North Metropolitan Region")
    end

    it "names a region as the Electoral Commission does" do
      entry("MLC South-West from 22 May 2021 to 21 May 2025. Defeated 8 March 2025.", retired: "2025")
      expect(former.stints.last.seat).to eq("South West Region")
    end

    it "puts a region the entry gives as an Assembly seat in the Council" do
      entry("MLA South West Region from 22 May 2021 to 21 May 2025. Defeated 8 March 2025.", retired: "2025")
      expect(former.stints.last.house).to eq("MLC")
    end

    it "starts a member elected on a recount on the recount, before they were sworn in" do
      entry("MLC South West Region from 19 September 2023 to 21 May 2025. Elected for the South West Region on " \
            "19 September 2023 following a recount to fill the vacancy.", retired: "2025", elected: "28 September 2023")
      expect(former.stints.first.entered).to eq(Date.new(2023, 9, 19))
    end
  end

  describe "#photo" do
    it "creates a missing biography cache on a first photo run" do
      cache = File.join(directory, "wa-members")
      fresh = described_class.new(cache_dir: cache, client: client, delay: 0, logger: Logger.new(nil))
      expect(fresh.photo(20)).to eq("photo bytes")
      expect(File.read(File.join(cache, "20.html"))).to eq(fixture("20.html"))
    end

    it "gives the bytes of the photo a register entry shows" do
      expect(fetcher.photo(20)).to eq("photo bytes")
    end

    it "asks for the photo as bytes, from the address the entry gives" do
      fetcher.photo(20)
      expect(client).to have_received(:get)
        .with("#{described_class::SITE}/parliament/library/mphistoricaldata.nsf/f55186aea595330c48258c5f002ff969/" \
              "66ac0c8151f05d4f48258a390031f3a8/Photo/0.84?OpenElement&FieldElemFormat=gif", binary: true)
    end

    it "gives nil for an entry with no photo" do
      expect(fetcher.photo(30)).to be_nil
    end

    it "reads an entry already in the cache" do
      File.write(File.join(directory, "20.html"), "<p>No photo here</p>")
      expect(fetcher.photo(20)).to be_nil
    end
  end
end
