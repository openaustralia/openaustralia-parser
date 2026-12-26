# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "nt_speakers"

RSpec.describe NtSpeakers do
  subject(:speakers) { described_class.new(csv) }

  let(:dir) { Dir.mktmpdir }
  let(:csv) { File.join(dir, "members.csv") }
  let(:day) { Date.new(2025, 5, 13) }

  before do
    File.write(csv, <<~CSV)
      member id,nt id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
      6000011,1,Ada Example,Legislative Assembly,Northpoint,Sample Party,24.8.2024,"",,""
      6000021,2,Bea Sample,Legislative Assembly,Southpoint,Sample Party,24.8.2024,"",,""
      6000031,3,Cy Sample,Legislative Assembly,Eastpoint,Sample Party,24.8.2024,"",,""
      6000041,4,Dee O'Placeholder,Legislative Assembly,Westpoint,Sample Party,24.8.2024,"",1.1.2025,resigned
    CSV
  end

  after { FileUtils.remove_entry(dir) }

  describe "#find" do
    it "finds a member by surname" do
      expect(speakers.find("Ms EXAMPLE", day)).to eq(1)
    end

    it "finds a member printed with an initial" do
      expect(speakers.find("A EXAMPLE", day)).to eq(1)
    end

    it "finds the Speaker who took the Chair" do
      expect(speakers.find("Madam SPEAKER", day, chair: "Example")).to eq(1)
    end

    it "finds no one for an unknown Speaker" do
      expect(speakers.find("Madam SPEAKER", day)).to be_nil
    end

    it "uses the division when two share a surname" do
      expect(speakers.find("Ms SAMPLE", day, role: "(Southpoint)")).to eq(2)
    end

    it "finds no one when two share a surname" do
      expect(speakers.find("Ms SAMPLE", day)).to be_nil
    end

    it "matches a curly apostrophe" do
      expect(speakers.find("Ms O’PLACEHOLDER", Date.new(2024, 9, 1))).to eq(4)
    end

    it "finds no one after they left" do
      expect(speakers.find("Ms O'PLACEHOLDER", day)).to be_nil
    end
  end
end
