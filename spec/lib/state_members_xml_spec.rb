# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/state_members_xml"
require "nokogiri"
require "tmpdir"

RSpec.describe StateMembersXML do
  subject(:xml) { described_class.new(state: "vic", id_offset: 4000000, data_dir: directory) }

  let(:directory) { Dir.mktmpdir }
  let(:people) { Nokogiri::XML(xml.people_xml) }
  let(:members) { Nokogiri::XML(xml.members_xml).search("member") }
  let(:header) { "member id,vic id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason" }
  let(:rows) do
    <<~CSV
      4000011,1,Pat Placeholder,Legislative Assembly,Example East,Example Party,1.2.1990,by_election,3.4.1995,resigned
      4000012,1,Pat Placeholder,Legislative Council,Example East,Sample & Co Party,5.6.1996,,,
      4000021,2,Sam Specimen,Legislative Assembly,Example East,,,,7.8.1950,not_a_reason
    CSV
  end

  before do
    FileUtils.mkdir_p(File.join(directory, "vic"))
    File.write(File.join(directory, "person-links.csv"), "person id,state,state id,name\n10555,VIC,1,Pat Placeholder\n10556,NSW,2,Someone Else\n")
    File.write(File.join(directory, "person-guids.csv"), "guid,parliament,id,name\nguid-pat,VIC,1,Pat Placeholder\nguid-sam,VIC,2,Sam Specimen\n")
    File.write(File.join(directory, "person-guid-redirects.csv"), "old guid,new guid\nguid-old-pat,guid-pat\n")
    File.write(File.join(directory, "vic", "people.csv"), "vic id,title,first name,last name\n1,The Hon,Pat,Placeholder\n2,,Sam,Specimen\n")
    File.write(File.join(directory, "vic", "members.csv"), "#{header}\n#{rows}")
  end

  after { FileUtils.remove_entry(directory) }

  it "writes a term with the federal attributes" do
    expect(members.first.to_h).to eq(
      "id" => "uk.org.publicwhip/member/4000011", "house" => "vic_assembly", "title" => "The Hon", "firstname" => "Pat",
      "lastname" => "Placeholder", "division" => "Example East", "party" => "Example Party", "fromdate" => "1990-02-01",
      "todate" => "1995-04-03", "fromwhy" => "by_election", "towhy" => "resigned"
    )
  end

  it "marks a term with no end as still in office" do
    expect(members[1].to_h).to include("house" => "vic_council", "party" => "Sample & Co Party", "todate" => "9999-12-31", "towhy" => "still_in_office")
  end

  it "writes unknown for a missing start and a reason twfy doesn't have" do
    expect(members[2].to_h).to include("fromdate" => "1000-01-01", "fromwhy" => "unknown", "towhy" => "unknown")
  end

  it "gives linked people their person id in the other parliament, and everyone else their state one" do
    expect(people.search("person").map { |p| p[:id] }).to eq(%w[uk.org.publicwhip/person/10555 uk.org.publicwhip/person/4000002])
  end

  it "gives each person their permanent id, and the ids it replaced" do
    expect(people.search("person").to_h { |p| [p[:guid], p.search("guidredirect").map(&:to_h)] }).to eq(
      "guid-pat" => [{ "oldguid" => "guid-old-pat", "newguid" => "guid-pat" }], "guid-sam" => []
    )
  end

  it "stops when someone has no permanent id" do
    File.write(File.join(directory, "person-guids.csv"), "guid,parliament,id,name\nguid-pat,VIC,1,Pat Placeholder\n")
    expect { people }.to raise_error(PersonGuids::Error, /VIC person 2 has no row in person-guids.csv/)
  end

  it "lists each person's terms, marking the current one" do
    expect(people.search("person").first.search("office").map(&:to_h)).to eq(
      [{ "id" => "uk.org.publicwhip/member/4000011" }, { "current" => "yes", "id" => "uk.org.publicwhip/member/4000012" }]
    )
  end

  it "lists an electorate once for each chamber, with ids clear of the federal ones" do
    divisions = Nokogiri::XML(xml.divisions_xml).search("division")
    expect(divisions.map { |d| [d[:id], d[:house], d.at("name")[:text]] }).to eq(
      [["uk.org.publicwhip/cons/4000001", "vic_assembly", "Example East"], ["uk.org.publicwhip/cons/4000002", "vic_council", "Example East"]]
    )
  end

  describe "#write" do
    def output = File.join(directory, "out")

    def published = Dir[File.join(output, "*")].to_h { |path| [File.basename(path), File.read(path)] }

    before do
      FileUtils.mkdir_p(output)
      %w[people.xml members.xml divisions.xml].each { |name| File.write(File.join(output, name), "old") }
    end

    it "replaces the files, leaving nothing else behind" do
      xml.write(output)
      expect(published).to eq("people.xml" => xml.people_xml, "members.xml" => xml.members_xml, "divisions.xml" => xml.divisions_xml)
    end

    it "keeps the old files when it stops part way" do
      allow(File).to receive(:write).and_call_original
      allow(File).to receive(:write).with(/divisions/, anything).and_raise(Errno::ENOSPC)
      expect { xml.write(output) }.to raise_error(Errno::ENOSPC)
      expect(published).to include("people.xml" => "old", "members.xml" => "old", "divisions.xml" => "old")
    end
  end

  {
    "a member missing from people.csv" => ["4000031,3,No One,Legislative Assembly,,,,,,", /line 2: vic id 3 is not in people.csv/],
    "another person's id" => ["4000011,2,Pat Placeholder,Legislative Assembly,,,,,,", /'Pat Placeholder' is not vic id 2's name in people.csv, 'Sam Specimen'/],
    "an unknown chamber" => ["4000011,1,Pat Placeholder,Legislative Assemby,,,,,,", /unknown chamber 'Legislative Assemby'/],
    "a two-digit year" => ["4000011,1,Pat Placeholder,Legislative Assembly,,,1.2.90,,,", /'1.2.90' is not a d.m.yyyy date/],
    "a date that doesn't exist" => ["4000011,1,Pat Placeholder,Legislative Assembly,,,31.2.1990,,,", /'31.2.1990' is not a real date/]
  }.each do |mistake, (row, message)|
    describe "with #{mistake}" do
      let(:rows) { row }

      it "names the line and leaves published files alone" do
        output = File.join(directory, "out")
        expect { xml.write(output) }.to raise_error(described_class::Error, message)
        expect(File.exist?(output)).to be(false)
      end
    end
  end

  describe "with a term that ends before it starts" do
    let(:rows) { "4000011,1,Pat Placeholder,Legislative Assembly,,,1.2.1864,,1.1.1864,\n" }

    it "warns, and keeps the dates" do
      expect { members }.to output(/line 2: Pat Placeholder ends before it starts/).to_stderr
      expect(members.first.to_h).to include("fromdate" => "1864-02-01", "todate" => "1864-01-01")
    end
  end
end
