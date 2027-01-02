# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "webmock/rspec"
require "vic_members_fetcher"

RSpec.describe VicMembersFetcher do
  subject(:fetcher) { described_class.new(cache_dir: cache_dir, delay: 0, logger: Logger.new(nil)) }

  let(:cache_dir) { Dir.mktmpdir }
  let(:people) { fetcher.fetch[0] }
  let(:review) { fetcher.fetch[1] }
  let(:electorate_filter) do
    { "name" => "member-electorate", "items" => [{ "id" => "Exampleton" }, { "id" => "Testville" }] }
  end

  def base
    "https://www.parliament.vic.gov.au/api/search/members"
  end

  def hit(id, title, url, photo)
    { "id" => id, "title" => title, "url" => url, "house" => "10",
      "image" => photo && { "src" => "/4a0000/contentassets/abc/member-photo/#{photo}.jpg?width=120" } }
  end

  # A fictional current member's page, laid out as the Parliament's are.
  def current_page
    <<~HTML
      <main><h1>Ms Pat de Placeholder</h1><div>
        <span class="flex">Exampleton</span>
        <span class="flex"><a href="/members/member-search/?member-house=10">Legislative Assembly</a></span>
        <span class="flex"><a href="/members/member-search/?member-party=Sample Party">Sample Party</a></span>
      </div>
      <div id="electorate-represented-revealer"><show-more :items='["<strong>Exampleton</strong><text>&nbsp;</text>since 26 November 2022","<strong>Testville</strong><text>&nbsp;</text>29 November 2014 - 25 November 2022"]'></show-more></div>
      <div id="party-represented-revealer"><show-more :items='["<strong>Sample Party</strong><text>&nbsp;</text>since 1 July 2024","<strong>Other Party</strong><text>&nbsp;</text>29 November 2014 - 30 June 2024"]'></show-more></div>
      </main>
    HTML
  end

  # A fictional former member's page, with two electorates in two houses.
  def former_page
    <<~HTML
      <main><h1>Sam Specimen</h1>
        <div><h2>Party represented</h2><p class="flex mb-3"><span><strong>Example Party</strong></span></p></div>
        <p class="flex mb-3"><span><icon name="la"></icon> <strong>Testville</strong> (2 March 1999 - 29 November 2014)</span></p>
        <p class="flex mb-3"><span><icon name="lc"></icon> <strong>Sample Region</strong> (29 November 2014 - 26 November 2022)</span></p>
      </main>
    HTML
  end

  before do
    stub_request(:get, base).with(query: { "page" => "1", "pageSize" => "100" }).to_return(
      body: JSON.generate("result" => { "totalMatching" => 3, "filters" => [electorate_filter],
                                        "hits" => [hit("c", "No Photo", "/members/no-photo/", nil)] })
    )
    stub_request(:get, base).with(query: hash_including("member-electorate" => "Exampleton")).to_return(
      body: JSON.generate("result" => { "totalMatching" => 1, "hits" => [hit("a", "Pat de Placeholder", "/members/pat/", 9001)] })
    )
    stub_request(:get, base).with(query: hash_including("member-electorate" => "Testville")).to_return(
      body: JSON.generate("result" => { "totalMatching" => 1, "hits" => [hit("b", "Sam Specimen", "/members/sam/", 9002)] })
    )
    stub_request(:get, "https://www.parliament.vic.gov.au/members/pat/").to_return(body: current_page)
    stub_request(:get, "https://www.parliament.vic.gov.au/members/sam/").to_return(body: former_page)
  end

  after { FileUtils.remove_entry(cache_dir) }

  describe "#fetch" do
    it "keys people by the number in their photo" do
      expect(people.map(&:id)).to eq([9001, 9002])
    end

    it "splits a title and a last name with a particle" do
      expect(people[0].to_h.slice(:title, :first_name, :last_name)).to eq(title: "Ms", first_name: "Pat", last_name: "de Placeholder")
    end

    it "splits a current member's periods at each change" do
      expect(people[0].stints.map { |s| [s.electorate, s.party, s.entered.to_s, s.left.to_s] }).to eq(
        [["Testville", "Other Party", "2014-11-29", "2022-11-25"],
         ["Exampleton", "Other Party", "2022-11-26", "2024-06-30"],
         ["Exampleton", "Sample Party", "2024-07-01", ""]]
      )
    end

    it "takes an earlier seat's house from another page" do
      expect(people[0].stints.map(&:chamber).uniq).to eq(["Legislative Assembly"])
    end

    it "gives a former member each electorate with its house" do
      expect(people[1].stints.map { |s| [s.chamber, s.electorate] }).to eq([["Legislative Assembly", "Testville"], ["Legislative Council", "Sample Region"]])
    end

    it "ends a period the day before the next" do
      expect(people[1].stints[0].left).to eq(Date.new(2014, 11, 28))
    end

    context "when a seat and a party change on the same day" do
      before do
        page = current_page.sub("29 November 2014 - 30 June 2024", "29 November 2014 - 26 November 2022")
                           .sub("since 1 July 2024", "since 26 November 2022")
        stub_request(:get, "https://www.parliament.vic.gov.au/members/pat/").to_return(body: page)
      end

      it "keeps only the new party's period" do
        expect(people[0].stints.map { |s| [s.electorate, s.party, s.entered.to_s, s.left.to_s] }).to eq(
          [["Testville", "Other Party", "2014-11-29", "2022-11-25"], ["Exampleton", "Sample Party", "2022-11-26", ""]]
        )
      end
    end

    it "reads a former member's dates" do
      expect(people[1].stints[1].to_h.slice(:entered, :left)).to eq(entered: Date.new(2014, 11, 29), left: Date.new(2022, 11, 26))
    end

    it "reads a former member's party" do
      expect(people[1].stints.map(&:party).uniq).to eq(["Example Party"])
    end

    context "when a former member's page lists no electorate" do
      before do
        former = hit("b", "Sam Specimen", "/members/sam/", 9002).merge("subtitle" => "Former Member")
        stub_request(:get, base).with(query: hash_including("member-electorate" => "Testville")).to_return(
          body: JSON.generate("result" => { "totalMatching" => 1, "hits" => [former] })
        )
        page = '<main><div><h1>Sam Specimen</h1><span class="flex">Former Member</span></div></main>'
        stub_request(:get, "https://www.parliament.vic.gov.au/members/sam/").to_return(body: page)
      end

      it "leaves them out of the people" do
        expect(people.map(&:id)).not_to include(9002)
      end

      it "lists them for review" do
        expect(review.map { |entry| entry.slice(:name, :reason) }).to include(name: "Sam Specimen", reason: "the page lists no electorate or house")
      end
    end

    it "lists someone with no number for review" do
      expect(review).to eq([{ name: "No Photo", url: "https://www.parliament.vic.gov.au/members/no-photo/", reason: "no member number (the list has no photo)" }])
    end

    it "keeps each page it fetched" do
      fetcher.fetch
      expect(Dir.children(cache_dir).sort).to eq(["9001.html", "9002.html"])
    end
  end

  describe "#profiles" do
    it "gives each numbered member's profile page" do
      expect(fetcher.profiles).to eq(9001 => "/members/pat/", 9002 => "/members/sam/")
    end
  end

  describe "#profile_photo" do
    it "gives the photo the profile page shows" do
      stub_request(:get, "https://www.parliament.vic.gov.au/members/pat/").to_return(
        body: '<meta property="og:image" content="https://www.parliament.vic.gov.au/4a0001/contentassets/def/member-photo/9001.jpg" />'
      )
      expect(fetcher.profile_photo(9001, "/members/pat/")).to eq("/4a0001/contentassets/def/member-photo/9001.jpg")
    end

    it "gives nil when the profile page has no photo" do
      expect(fetcher.profile_photo(9001, "/members/pat/")).to be_nil
    end

    context "with a saved page that has changed" do
      before do
        stub_request(:get, "https://www.parliament.vic.gov.au/members/pat/").to_return(
          { body: "<p>No photo</p>" },
          { body: '<meta property="og:image" content="https://www.parliament.vic.gov.au/new/member-photo/9001.jpg" />' }
        )
        fetcher.profile_photo(9001, "/members/pat/")
      end

      it "keeps the saved page" do
        expect(fetcher.profile_photo(9001, "/members/pat/")).to be_nil
      end

      it "fetches it again with refresh" do
        expect(fetcher.profile_photo(9001, "/members/pat/", refresh: true)).to eq("/new/member-photo/9001.jpg")
      end
    end
  end

  describe "#split_name" do
    it "writes Hon. as The Hon" do
      expect(fetcher.send(:split_name, "Hon. Pat Placeholder")).to eq(["The Hon", "Pat", "Placeholder"])
    end

    it "keeps every title before the name" do
      expect(fetcher.send(:split_name, "The Hon. Dr. Sam Specimen")).to eq(["The Hon Dr", "Sam", "Specimen"])
    end
  end

  describe ".member_rows" do
    it "numbers a first Assembly and a first Council period 1 and 2" do
      expect(described_class.member_rows(people[1]).map(&:first)).to eq([4_090_021, 4_090_022])
    end

    it "writes dates as d.m.yyyy" do
      expect(described_class.member_rows(people[1])[0][6..8]).to eq(["2.3.1999", "", "28.11.2014"])
    end
  end

  describe ".write" do
    let(:output) { Dir.mktmpdir }

    before { described_class.write(output, people, review) }

    after { FileUtils.rm_rf(output) }

    it "heads people.csv with the vic id" do
      expect(File.readlines(File.join(output, "people.csv")).first.chomp).to eq("vic id,title,first name,last name,dob")
    end
  end
end
