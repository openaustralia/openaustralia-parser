# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../fetch-dobs"
require "tmpdir"

RSpec.describe DobFetcher do
  describe ".parse" do
    it "reads the NSW member XML" do
      expect(described_class.parse("nsw", "<DateOfBirth>Sun 15 February 1885</DateOfBirth>")).to eq(Date.new(1885, 2, 15))
    end

    it "reads a Victorian profile" do
      expect(described_class.parse("vic", "<p>Born: 21 July 1803 (Kennington, Surrey, England)</p>")).to eq(Date.new(1803, 7, 21))
    end

    it "reads the WA register" do
      body = %(<td class="label"><label for="BirthDate">Date of Birth</label></td>\n<td></td>\n<td>27 April 1866</td>)
      expect(described_class.parse("wa", body)).to eq(Date.new(1866, 4, 27))
    end

    it "reads a South Australian profile's date of birth" do
      body = %(<div class="detail-label">Date of Birth</div>\n  <div class="detail-value">05 April 1863</div>)
      expect(described_class.parse("sa", body)).to eq(Date.new(1863, 4, 5))
    end

    it "reads a South Australian profile's activities" do
      expect(described_class.parse("sa", %(<div class="detail-value">Born 3 March 1850 at Adelaide</div>))).to eq(Date.new(1850, 3, 3))
    end

    it "takes an NSW date on the 1st as partial" do
      expect(described_class.parse("nsw", "<DateOfBirth>Thu 01 January 1789</DateOfBirth>")).to be_nil
    end

    it "ignores a year alone" do
      expect(described_class.parse("sa", %(<div class="detail-value">Born circa 1815</div>))).to be_nil
    end
  end

  describe ".write" do
    let(:directory) { Dir.mktmpdir }
    let(:path) { File.join(directory, "people.csv") }

    before do
      File.write(path, "nsw id,title,first name,last name,dob\n1,Mr,Samuel,Example\n2,,Alex,Example,\n3,Ms,Jo,Example,1900-01-02\n")
      described_class.write(path, "nsw id", { 1 => Date.new(1901, 2, 3), 2 => Date.new(1902, 3, 4), 3 => Date.new(1999, 1, 1) })
    end

    after { FileUtils.rm_rf(directory) }

    it "adds the date to a row without a dob" do
      expect(File.readlines(path)[1]).to eq("1,Mr,Samuel,Example,1901-02-03\n")
    end

    it "fills a blank dob" do
      expect(File.readlines(path)[2]).to eq("2,,Alex,Example,1902-03-04\n")
    end

    it "keeps a dob already there" do
      expect(File.readlines(path)[3]).to eq("3,Ms,Jo,Example,1900-01-02\n")
    end
  end
end
