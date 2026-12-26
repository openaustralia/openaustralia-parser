# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "webmock/rspec"
require "sa_members_fetcher"

RSpec.describe SaMembersFetcher do
  subject(:fetcher) { described_class.new(cache_dir: cache_dir, delay: 0, logger: Logger.new(nil)) }

  let(:cache_dir) { Dir.mktmpdir }
  let(:list) do
    [entry(9001, "Hon", "Ada", "Example"), entry(9002, "Ms", "Bea", "Sample AM KC"), entry(9003, "Mr", "Cy", "Nohistory"),
     entry(9004, "Mr", "Di", "Elsewhere"), entry(9005, "Mr", "Ed", "Marker")]
  end

  def entry(id, title, first, last)
    { "pm_Id" => id, "pm_Title" => title, "pm_FirstName" => first, "pm_LastName" => last,
      "pm_DateOfBirth" => "1900-01-01T00:00:00" }
  end

  # A fictional member's page, with an "Electoral History" row for each period.
  def page(rows)
    history = rows.map do |dates, district, house, party, reason|
      cells = [district, house, party, reason].compact.map { |c| "<div>#{c}</div>" }.join
      %(<div class="detail-row "><div class="detail-label">#{dates}</div><div class="detail-value">#{cells}</div></div>)
    end.join
    header = %(<div class="detail-header-row"><div class="detail-label">Date</div>) +
             %(<div class="detail-value"><div>District</div><div>House</div></div></div>)
    <<~HTML
      <html><body>
      <div class="detail-section electoral-history"><h2>Electoral History</h2>#{header}#{history}</div>
      <div class="detail-section offices-held"><h2>Offices Held</h2>
      <div class="detail-row "><div class="detail-label">01 Jan 2020 - Current</div><div class="detail-value">Minister</div></div>
      </div></body></html>
    HTML
  end

  def stub_member(id, rows)
    stub_request(:get, "#{SaMembersFetcher::MEMBER_URL}#{id}").to_return(body: page(rows))
  end

  def people_and_review
    @people_and_review ||= fetcher.fetch
  end

  def person(id)
    people_and_review.first.find { |p| p.id == id }
  end

  def rows(id)
    described_class.member_rows(person(id))
  end

  before do
    stub_request(:post, SaMembersFetcher::LIST_URL).to_return(body: JSON.generate(list))
    stub_member(9001, [["05 May 2026 - Current", "Testville", "House of Assembly", "Independent"],
                       ["17 Mar 2018 - 05 May 2026", "Testville", "House of Assembly", "Example Party", "Changed Party"],
                       ["15 Mar 2014 - 16 Mar 2018", "Sampleton", "Legislative Council", "Example Party", "Moved House"]])
    stub_member(9002, [["12 Jul 1975 - 24 Nov 1989", "Fictionburgh", "House of Assembly", "Example Party", "Not Re-elected"]])
    stub_member(9003, [])
    stub_member(9004, [["01 Jan 1900 - 01 Jan 1901", "Northland", "Territorial Assembly", "Example Party"]])
    stub_member(9005, [["15 Oct 2007 - Current", "Resigned", "", "Unknown", ""],
                       ["11 Oct 1997 - 15 Oct 2007", "The State", "Legislative Council", "Unknown", ""],
                       ["- 15 Oct 2007", "The State", "Legislative Council", "Unknown", ""]])
  end

  after { FileUtils.rm_rf(cache_dir) }

  describe "#fetch" do
    it "asks for everyone, current and former" do
      people_and_review
      expect(a_request(:post, SaMembersFetcher::LIST_URL).with(body: hash_including("formerMembers" => 1, "memberType" => "All")))
        .to have_been_made
    end

    it "writes Hon as The Hon" do
      expect(person(9001).title).to eq("The Hon")
    end

    it "leaves honours out of the last name" do
      expect(person(9002).last_name).to eq("Sample")
    end

    it "leaves out a row with no house" do
      expect(person(9005).stints.size).to eq(1)
    end

    it "takes the reason from a row with no house" do
      expect(person(9005).stints.first.reason).to eq("Resigned")
    end

    it "leaves an unknown party blank" do
      expect(person(9005).stints.first.party).to eq("")
    end

    it "puts the periods in order" do
      expect(person(9001).stints.map(&:entered)).to eq([Date.new(2014, 3, 15), Date.new(2018, 3, 17), Date.new(2026, 5, 5)])
    end

    it "ends a period the day before the next" do
      expect(person(9001).stints[1].left).to eq(Date.new(2026, 5, 4))
    end

    it "leaves a current period open" do
      expect(person(9001).stints.last.left).to be_nil
    end

    it "lists someone with no history for review" do
      expect(people_and_review.last.map { |r| r[:reason] }).to include("the page lists no electoral history")
    end

    it "lists a period in another house for review" do
      expect(people_and_review.last.map { |r| r[:reason] }).to include("a period is in Territorial Assembly")
    end

    it "reads a page from the cache the second time" do
      fetcher.fetch
      described_class.new(cache_dir: cache_dir, delay: 0, logger: Logger.new(nil)).fetch
      expect(a_request(:get, "#{SaMembersFetcher::MEMBER_URL}9002")).to have_been_made.once
    end
  end

  describe ".member_rows" do
    it "numbers a first Council period 2" do
      expect(rows(9001).first.first).to eq(5_090_012)
    end

    it "numbers a first Assembly period 1" do
      expect(rows(9001)[1].first).to eq(5_090_011)
    end

    it "numbers a later period from 3" do
      expect(rows(9001).last.first).to eq(5_090_013)
    end

    it "codes a move to the other house" do
      expect(rows(9001).first.last).to eq("general_election")
    end

    it "codes a change of party" do
      expect(rows(9001)[1].last).to eq("changed_party")
    end

    it "starts the next period with the change" do
      expect(rows(9001).last[7]).to eq("changed_party")
    end

    it "codes a lost election" do
      expect(rows(9002).first.last).to eq("general_election_standing")
    end

    it "leaves a current period's reason blank" do
      expect(rows(9001).last.last).to eq("")
    end

    it "writes dates as members.csv does" do
      expect(rows(9002).first.values_at(6, 8)).to eq(["12.7.1975", "24.11.1989"])
    end
  end

  describe ".write" do
    let(:output) { Dir.mktmpdir }

    before { described_class.write(output, *people_and_review) }

    after { FileUtils.rm_rf(output) }

    it "heads people.csv with the sa id" do
      expect(File.readlines(File.join(output, "people.csv")).first.chomp).to eq("sa id,title,first name,last name,dob")
    end
  end
end
