# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../find-state-duplicates"
require "tmpdir"

RSpec.describe StateDuplicates do
  let(:directory) { Dir.mktmpdir }
  let(:federal_people) do
    <<~CSV
      person count,aph id,name,birthday,alt name,,,,,
      1,AAA,Ron Leslie Doyle Boswell,,Ronald Leslie Doyle Boswell,,,,,
      2,BBB,Sam Q Example,,,Samuel Example,,,,
    CSV
  end

  let(:kinds) { described_class.new(data_dir: directory, state: "nsw").matches.to_h { |m| [m.state_id, m.kind] } }

  before do
    FileUtils.mkdir_p(File.join(directory, "nsw"))
    File.write(File.join(directory, "people.csv"), federal_people)
    File.write(File.join(directory, "representatives.csv"), "name,Date of election,Date ceased to be a Member\n")
    File.write(File.join(directory, "senators.csv"), "name,Date of election,Date ceased to be a Member\n")
    File.write(File.join(directory, "person-links.csv"), "person id,state,state id,name\n")
    File.write(File.join(directory, "person-not-links.csv"), "#{pair_header}\n")
    File.write(File.join(directory, "person-unsure.csv"), "#{pair_header}\n")
    File.write(File.join(directory, "nsw", "people.csv"), <<~CSV)
      nsw id,title,first name,last name
      1,Mr,Ronald,Boswell
      2,Mr,Samuel,Example
    CSV
    File.write(File.join(directory, "nsw", "members.csv"), <<~CSV)
      member id,nsw id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
      3000011,1,Ronald Boswell,Legislative Assembly,,,1.1.1990,,1.1.1994,
      3000021,2,Samuel Example,Legislative Assembly,,,1.1.1990,,1.1.1994,
    CSV
  end

  after { FileUtils.remove_entry(directory) }

  def pair_header = "person id,state,state id,name,other name,evidence"

  def check = described_class.new(data_dir: directory, state: "nsw").matches.find { |m| m.state_id == 2 }

  # A fictional Victorian member with the same name as NSW member 2, Samuel Example.
  def add_victoria
    FileUtils.mkdir_p(File.join(directory, "vic"))
    File.write(File.join(directory, "vic", "people.csv"), "vic id,title,first name,last name\n2,Mr,Samuel,Example\n")
    File.write(File.join(directory, "vic", "members.csv"), <<~CSV)
      member id,vic id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
      4000021,2,Samuel Example,Legislative Assembly,,,1.1.1950,,1.1.1954,
    CSV
  end

  it "reports the strongest kind over every name, not the first that matches" do
    expect(kinds[1]).to eq("middle name")
  end

  it "reads every alternate name, not only the first alt name column" do
    expect(kinds[2]).to eq("full name")
  end

  describe "#matches" do
    context "with the pair in person-not-links.csv" do
      before { File.write(File.join(directory, "person-not-links.csv"), "#{pair_header}\n10002,NSW,2,Samuel Example,Sam Q Example,\n") }

      it "marks it different" do
        expect(check.different).to be(true)
      end
    end

    context "with the pair in person-unsure.csv" do
      before { File.write(File.join(directory, "person-unsure.csv"), "#{pair_header}\n10002,NSW,2,Samuel Example,Sam Q Example,\n") }

      it "marks it unsure" do
        expect(check.unsure).to be(true)
      end
    end

    context "with a pair written from the other state's side" do
      before do
        add_victoria
        File.write(File.join(directory, "person-not-links.csv"), "#{pair_header}\n4000002,NSW,2,Samuel Example,Samuel Example,\n")
      end

      it "marks it different from both sides" do
        expect(described_class.new(data_dir: directory, state: "vic").matches.find { |m| m.other == "nsw" }.different).to be(true)
      end
    end

    context "with different dates of birth on both sides" do
      before do
        add_victoria
        File.write(File.join(directory, "nsw", "people.csv"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1901-02-03\n")
        File.write(File.join(directory, "vic", "people.csv"), "vic id,title,first name,last name,dob\n2,Mr,Samuel,Example,1931-04-05\n")
      end

      it "settles the pair" do
        expect(described_class.new(data_dir: directory, state: "nsw").matches.find { |m| m.other == "vic" }.settled?).to be(true)
      end
    end

    context "with the same date of birth on both sides" do
      before do
        add_victoria
        File.write(File.join(directory, "nsw", "people.csv"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1901-02-03\n")
        File.write(File.join(directory, "vic", "people.csv"), "vic id,title,first name,last name,dob\n2,Mr,Samuel,Example,1901-02-03\n")
      end

      it "leaves the pair unchecked" do
        expect(described_class.new(data_dir: directory, state: "nsw").matches.find { |m| m.other == "vic" }.settled?).to be(false)
      end
    end

    context "with an impossible date of birth" do
      before { File.write(File.join(directory, "nsw", "people.csv"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1901-02-30\n") }

      it "takes it as unknown" do
        expect(check.state_dob).to be_nil
      end
    end

    context "with a federal birthday and a state year alone" do
      let(:federal_people) do
        <<~CSV
          person count,aph id,name,birthday,alt name,,,,,
          2,BBB,Samuel Example,1901-2-3,,,,,,
        CSV
      end

      before { File.write(File.join(directory, "nsw", "people.csv"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1931\n") }

      it "leaves the pair unchecked" do
        expect(check.settled?).to be(false)
      end
    end

    context "with the other state's person linked to this one" do
      before do
        add_victoria
        File.write(File.join(directory, "person-links.csv"), "person id,state,state id,name\n3000002,VIC,2,Samuel Example\n")
      end

      it "counts it as linked from this side" do
        expect(described_class.new(data_dir: directory, state: "nsw").matches.find { |m| m.other == "vic" }.linked).to be(true)
      end
    end
  end

  describe "#report" do
    it "returns how many pairs are unchecked" do
      expect { expect(described_class.new(data_dir: directory, state: "nsw").report).to eq(2) }.to output.to_stdout
    end
  end

  describe "#summary" do
    it "counts the unchecked pairs in each house" do
      stub_const("ENV", ENV.to_h.except("GITHUB_ACTIONS"))
      expect { described_class.new(data_dir: directory, state: "nsw").summary }
        .to output("nsw: 2 unchecked\n  Legislative Assembly: 2\n").to_stdout
    end

    it "warns on GitHub Actions" do
      stub_const("ENV", ENV.to_h.merge("GITHUB_ACTIONS" => "true"))
      expect { described_class.new(data_dir: directory, state: "nsw").summary }.to output(/::warning title=Possible duplicates::nsw has 2/).to_stdout
    end
  end

  describe ".run" do
    context "with summary and an unchecked pair" do
      it "prints the counts without exiting" do
        expect { described_class.run(data_dir: directory, states: ["nsw"], check: false, summary: true) }
          .to output(/Legislative Assembly: 2/).to_stdout
      end
    end

    context "with check and an unchecked pair" do
      it "exits 1" do
        expect { described_class.run(data_dir: directory, states: ["nsw"], check: true) }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }.and output.to_stdout
      end
    end

    context "with check and every pair settled" do
      before do
        File.write(File.join(directory, "person-not-links.csv"),
                   "#{pair_header}\n10001,NSW,1,Ronald Boswell,Ron Leslie Doyle Boswell,\n10002,NSW,2,Samuel Example,Sam Q Example,\n")
      end

      it "doesn't exit" do
        expect { described_class.run(data_dir: directory, states: ["nsw"], check: true) }.to output(/no unchecked/).to_stdout
      end

      it "doesn't exit when settled pairs are shown too" do
        expect { described_class.run(data_dir: directory, states: ["nsw"], check: true, all: true) }.to output(/\[different\]/).to_stdout
      end

      it "shows a pair born apart" do
        add_victoria
        File.write(File.join(directory, "nsw", "people.csv"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1901-02-03\n")
        File.write(File.join(directory, "vic", "people.csv"), "vic id,title,first name,last name,dob\n2,Mr,Samuel,Example,1931-04-05\n")
        expect { described_class.run(data_dir: directory, states: ["nsw"], check: false, all: true) }.to output(/\[born apart\]/).to_stdout
      end
    end
  end

  describe ".parse_args" do
    it "checks every state with --state=all" do
      expect(described_class.parse_args(["--state=all"])[:states]).to eq(described_class::ID_OFFSETS.keys)
    end

    it "prints only the counts with --summary" do
      expect(described_class.parse_args(["--summary"])[:summary]).to be(true)
    end
  end
end
