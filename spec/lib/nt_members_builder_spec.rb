# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "nt_members_builder"

RSpec.describe NtMembersBuilder do
  subject(:builder) { described_class.new(spreadsheet, existing_people: existing) }

  let(:existing) { [] }
  let(:assemblies) do
    [NtMembersSpreadsheet::Assembly.new(number: 1, elected: Date.new(2001, 1, 6), until: Date.new(2005, 1, 8)),
     NtMembersSpreadsheet::Assembly.new(number: 2, elected: Date.new(2005, 1, 8), until: nil)]
  end
  let(:rows) { [] }
  let(:spreadsheet) { Struct.new(:rows, :assemblies).new(rows, assemblies) }
  let(:people) { builder.people }

  # A fictional workbook row. Dates are written the way .date reads them.
  def row(assembly, member, division, from, to, party = "CLP", remarks = "")
    NtMembersSpreadsheet::Row.new(assembly: assembly, member: member, division: division, from: from, to: to.to_s,
                                  party: party, remarks: remarks)
  end

  def person(last_name)
    people.find { |p| p.last_name == last_name }
  end

  # The review list fills as people are built.
  def reasons
    people
    builder.review.map { |r| r[:reason] }
  end

  describe "#people" do
    context "with a member re-elected in the same division" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05"), row(2, "Ada Example", "Northpoint", "8/1/05", nil)] }

      it "gives one period" do
        expect(person("Example").periods.map(&:entered)).to eq([Date.new(2001, 1, 6)])
      end
    end

    context "with a member who moved division" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05"), row(2, "Ada Example", "Eastpoint", "8/1/05", nil)] }

      it "ends the first the day before the second" do
        expect(person("Example").periods.first.left).to eq(Date.new(2005, 1, 7))
      end

      it "says the first ended at the election" do
        expect(person("Example").periods.first.reason).to eq("general_election")
      end
    end

    context "with a nickname in one Assembly only" do
      let(:rows) do
        [row(1, "Robert (Bob) Sample", "Northpoint", "6/1/01", "8/1/05"), row(2, "Bob Sample", "Eastpoint", "8/1/05", nil)]
      end

      it "finds one person" do
        expect(people.size).to eq(1)
      end

      it "uses the nickname" do
        expect(person("Sample").first_name).to eq("Bob")
      end
    end

    context "with two people sharing a last name" do
      let(:rows) do
        [row(1, "Alline (Dawn) Sample", "Northpoint", "6/1/01", "8/1/05"), row(2, "Delia Sample", "Eastpoint", "8/1/05", nil)]
      end

      it "keeps them apart" do
        expect(people.size).to eq(2)
      end
    end

    context "with a two-word last name" do
      let(:rows) { [row(1, "Cy Ah Example", "Northpoint", "6/1/01", nil)] }

      it "keeps both words" do
        expect(person("Ah Example").first_name).to eq("Cy")
      end
    end

    context "with remarks saying why a member left" do
      let(:rows) do
        [row(1, "Ada Example", "Northpoint", "6/1/01", "1/6/02", "CLP", "Resigned"),
         row(1, "Bea Sample", "Southpoint", "6/1/01", "1/6/03", "ALP", "Passed away 1/6/03"),
         row(1, "Cy Other", "Eastpoint", "6/1/01", "8/1/05", "IND", "Defeated"),
         row(1, "Di Further", "Westpoint", "6/1/01", "8/1/05", "IND", "Retired")]
      end

      it "codes each reason" do
        expect(people.map { |p| p.periods.first.reason }).to eq(%w[resigned died general_election_standing retired])
      end
    end

    context "with a resignation from an office" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", "1/6/02", "CLP", "Resigned as Speaker 1/3/02")] }

      it "doesn't take it as leaving" do
        expect(person("Example").periods.first.reason).to be_nil
      end

      it "asks for a reason" do
        expect(reasons).to include("left on 2002-06-01 with no reason given")
      end
    end

    context "with a party change in an Assembly" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", nil, "ALP / IND", "Resigned ALP 1/1/03")] }

      it "keeps the first party" do
        expect(person("Example").periods.first.party).to eq("Australian Labor Party")
      end

      it "asks for it to be split" do
        expect(reasons.first).to include("the party changed (ALP / IND)")
      end
    end

    context "with a party the key doesn't list" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", nil, "XYZ")] }

      it "leaves the row out" do
        expect(person("Example").periods).to be_empty
      end

      it "says why" do
        expect(reasons.first).to include("a party the workbook's key doesn't list")
      end
    end

    context "with a row that ends before it starts" do
      let(:rows) { [row(1, "Ada Example", "Northpoint", "1/6/03", "1/6/02")] }

      it "says so" do
        expect(reasons.first).to include("it ended (2002-06-01) before it started (2003-06-01)")
      end
    end

    context "with two members in one division at once" do
      let(:rows) do
        [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05", "CLP", "Resigned"),
         row(1, "Bea Sample", "Northpoint", "1/6/03", nil, "ALP", "By-election")]
      end

      it "says so" do
        expect(reasons).to include("holds Northpoint on the same days as Bea Sample")
      end
    end

    context "with a seat changing hands at an election" do
      let(:rows) do
        [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05"), row(2, "Bea Sample", "Northpoint", "8/1/05", nil)]
      end

      it "doesn't flag the shared election day" do
        expect(reasons).to be_empty
      end
    end

    context "with a member back after missing an Assembly" do
      let(:assemblies) do
        [NtMembersSpreadsheet::Assembly.new(number: 1, elected: Date.new(2001, 1, 6), until: Date.new(2005, 1, 8)),
         NtMembersSpreadsheet::Assembly.new(number: 2, elected: Date.new(2005, 1, 8), until: Date.new(2009, 1, 10)),
         NtMembersSpreadsheet::Assembly.new(number: 3, elected: Date.new(2009, 1, 10), until: nil)]
      end
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05"), row(3, "Ada Example", "Northpoint", "10/1/09", nil)] }

      it "keeps the gap" do
        expect(person("Example").periods.map(&:left)).to eq([Date.new(2005, 1, 8), nil])
      end
    end

    context "with an existing people.csv" do
      let(:existing) { [{ "nt id" => "7", "first name" => "Bea", "last name" => "Sample" }] }
      let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", nil), row(1, "Bea Sample", "Southpoint", "6/1/01", nil)] }

      it "keeps everyone's number" do
        expect(person("Sample").id).to eq(7)
      end

      it "numbers newcomers after it" do
        expect(person("Example").id).to eq(8)
      end
    end

    context "with a nickname, rebuilt from its own people.csv" do
      let(:rows) { [row(1, "Robert (Bob) Sample", "Northpoint", "6/1/01", nil)] }
      let(:existing) { [{ "nt id" => "7", "first name" => "Bob", "last name" => "Sample" }] }

      it "keeps the number" do
        expect(person("Sample").id).to eq(7)
      end
    end
  end

  describe ".member_rows" do
    let(:rows) do
      [row(1, "Ada Example", "Northpoint", "6/1/01", "8/1/05"), row(2, "Ada Example", "Eastpoint", "8/1/05", nil)]
    end

    it "numbers each period" do
      expect(described_class.member_rows(person("Example")).map(&:first)).to eq([6_000_011, 6_000_013])
    end

    it "writes dates as the members files do" do
      expect(described_class.member_rows(person("Example")).first.values_at(6, 8)).to eq(["6.1.2001", "7.1.2005"])
    end
  end

  describe ".write" do
    let(:rows) { [row(1, "Ada Example", "Northpoint", "6/1/01", nil)] }

    def written(file)
      Dir.mktmpdir do |directory|
        described_class.write(directory, people, builder.review)
        File.read(File.join(directory, file))
      end
    end

    it "writes people.csv" do
      expect(written("people.csv")).to eq("nt id,title,first name,last name,dob\n1,\"\",Ada,Example\n")
    end

    it "keeps the dates of birth already in people.csv" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "people.csv")
        File.write(path, "nt id,title,first name,last name,dob\n1,\"\",Ada,Example,1950-02-03\n")
        described_class.write(directory, people, builder.review)
        expect(File.readlines(path).last).to eq("1,\"\",Ada,Example,1950-02-03\n")
      end
    end

    it "writes members.csv" do
      expect(written("members.csv").lines.last)
        .to eq("6000011,1,Ada Example,Legislative Assembly,Northpoint,Country Liberal Party,6.1.2001,\"\",\"\",\"\"\n")
    end
  end
end
