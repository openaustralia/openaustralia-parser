# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "act_speakers"

RSpec.describe ActSpeakers do
  subject(:speakers) { described_class.new(File.join(dir, "members.csv")) }

  let(:dir) { Dir.mktmpdir }
  let(:day) { Date.new(2025, 5, 13) }

  before do
    File.write(File.join(dir, "people.csv"), <<~CSV)
      act id,title,first name,last name
      1,Ms,Ada,Example
      2,Mr,Ben,Sample
      3,Ms,Cy,Sample
      4,Mr,Gus,Sample
      5,Dr,Dee,O’Placeholder
    CSV
    File.write(File.join(dir, "members.csv"), <<~CSV)
      member id,act id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
      10000011,1,Ada Example,Legislative Assembly,Kurrajong,,19.10.2024,general_election,,
      10000021,2,Ben Sample,Legislative Assembly,Yerrabi,,19.10.2024,general_election,,
      10000031,3,Cy Sample,Legislative Assembly,Brindabella,,19.10.2024,general_election,,
      10000041,4,Gus Sample,Legislative Assembly,Kurrajong,,19.10.2024,general_election,,
      10000051,5,Dee O’Placeholder,Legislative Assembly,Ginninderra,,19.10.2024,general_election,1.1.2025,resigned
    CSV
  end

  after { FileUtils.remove_entry(dir) }

  describe "#find" do
    it "finds a member by title and surname" do
      expect(speakers.find("MS EXAMPLE", day)).to eq(1)
    end

    it "finds a member named in mixed case" do
      expect(speakers.find("Ms Example", day)).to eq(1)
    end

    it "uses the title when two share a surname" do
      expect(speakers.find("MS SAMPLE", day)).to eq(3)
    end

    it "uses the electorate when the title doesn't tell them apart" do
      expect(speakers.find("MR SAMPLE", day, role: "(Yerrabi—Minister for Examples)")).to eq(2)
    end

    it "finds no one when nothing tells them apart" do
      expect(speakers.find("MR SAMPLE", day)).to be_nil
    end

    it "uses the first name in a division" do
      expect(speakers.find("Gus Sample", day)).to eq(4)
    end

    it "finds the member in the Chair" do
      expect(speakers.find("MR SPEAKER", day, chair: "Ms Example")).to eq(1)
    end

    it "finds no one in the Chair when the day doesn't say who" do
      expect(speakers.find("MR SPEAKER", day)).to be_nil
    end

    it "matches a straight apostrophe to a curly one" do
      expect(speakers.find("DR O'PLACEHOLDER", Date.new(2024, 11, 1))).to eq(5)
    end

    it "finds no one after they left" do
      expect(speakers.find("DR O’PLACEHOLDER", day)).to be_nil
    end
  end
end
