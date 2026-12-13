# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "nt_members_spreadsheet"

RSpec.describe NtMembersSpreadsheet do
  subject(:spreadsheet) { described_class.new(path) }

  let(:path) { File.join(Dir.mktmpdir, "members.xlsx") }

  # A fictional workbook laid out as the Parliament's: one sheet an Assembly, the title in row 4, the header in row 5.
  # Strings go in the shared strings part, as Excel writes them; numbers are cells of their own.
  def workbook(sheets)
    strings = []
    string = ->(text) { strings.index(text) || ((strings << text).size - 1) }
    xml = sheets.map do |title, rows|
      all = [[nil, "LEGISLATIVE ASSEMBLY OF THE NORTHERN TERRITORY"], [], [], [nil, title],
             ["Member", "Electorate Divison", "From", "To", "Party Affiliation", "Remarks"]] + rows
      data = all.each_with_index.map do |cells, i|
        row = cells.each_with_index.filter_map do |value, column|
          ref = "#{('A'.ord + column).chr}#{i + 1}"
          case value
          when nil then nil
          when Integer then %(<c r="#{ref}"><v>#{value}</v></c>)
          else %(<c r="#{ref}" t="s"><v>#{string.call(value)}</v></c>)
          end
        end
        %(<row r="#{i + 1}">#{row.join}</row>)
      end
      %(<worksheet xmlns="#{described_class::NS['m']}"><sheetData>#{data.join}</sheetData></worksheet>)
    end
    write(sheets.keys, xml, strings)
  end

  def write(names, sheets, strings)
    m = described_class::NS["m"]
    Zip::File.open(path, create: true) do |zip|
      zip.get_output_stream("xl/workbook.xml") do |f|
        f << %(<workbook xmlns="#{m}" xmlns:r="#{described_class::NS['r']}"><sheets>)
        names.each_index { |i| f << %(<sheet name="#{i + 1}th Assembly " sheetId="#{i + 1}" r:id="rId#{i + 1}"/>) }
        f << "</sheets></workbook>"
      end
      zip.get_output_stream("xl/_rels/workbook.xml.rels") do |f|
        f << "<Relationships>"
        names.each_index { |i| f << %(<Relationship Id="rId#{i + 1}" Target="worksheets/sheet#{i + 1}.xml"/>) }
        f << "</Relationships>"
      end
      sheets.each_with_index { |sheet, i| zip.get_output_stream("xl/worksheets/sheet#{i + 1}.xml") { |f| f << sheet } }
      zip.get_output_stream("xl/sharedStrings.xml") do |f|
        f << %(<sst xmlns="#{m}">#{strings.map { |s| "<si><t>#{s}</t></si>" }.join}</sst>)
      end
    end
  end

  before do
    workbook(
      "First Assembly: Elected on 7 March 1987 until 27 October 1990" => [
        ["Ada Example", "Northpoint", 31_843, 33_172, "CLP", "Speaker"],
        [nil, nil, 32_025, nil, nil, "Re-election"],
        ["Bea (Bee) Sample", "Southpoint (Formerly Westpoint)", 31_843, 32_000, "ALP / IND", "Resigned"]
      ],
      "Second Assembly: Elected on 27 October 1990 until Current" => [
        ["Ada Example", "Northpoint", 33_172, nil, "CLP", nil]
      ]
    )
  end

  describe "#rows" do
    it "reads a row for each member" do
      expect(spreadsheet.rows.map(&:member)).to eq(["Ada Example", "Bea (Bee) Sample", "Ada Example"])
    end

    it "numbers rows by their sheet's Assembly" do
      expect(spreadsheet.rows.map(&:assembly)).to eq([1, 1, 2])
    end

    it "keeps every column" do
      expect(spreadsheet.rows[1].to_h).to include(division: "Southpoint (Formerly Westpoint)", from: "31843",
                                                  to: "32000", party: "ALP / IND", remarks: "Resigned")
    end

    context "with a row that has no member" do
      it "adds its date to the remarks above" do
        expect(spreadsheet.rows.first.remarks).to eq("Speaker 5/9/1987 Re-election")
      end
    end
  end

  describe "#assemblies" do
    it "reads when each was elected" do
      expect(spreadsheet.assemblies.map(&:elected)).to eq([Date.new(1987, 3, 7), Date.new(1990, 10, 27)])
    end

    it "reads when each ended" do
      expect(spreadsheet.assemblies.first.until).to eq(Date.new(1990, 10, 27))
    end

    it "leaves the current one open" do
      expect(spreadsheet.assemblies.last.until).to be_nil
    end
  end

  describe ".date" do
    it "reads an Excel day number" do
      expect(described_class.date("45528")).to eq(Date.new(2024, 8, 24))
    end

    it "reads a written date" do
      expect(described_class.date("21/03/23")).to eq(Date.new(2023, 3, 21))
    end

    it "is nil for a blank" do
      expect(described_class.date("")).to be_nil
    end
  end

  context "with a file that isn't a workbook" do
    it "says so" do
      File.write(path, "not a zip")
      expect { spreadsheet }.to raise_error(described_class::Error)
    end
  end
end
