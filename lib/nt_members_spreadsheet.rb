# frozen_string_literal: true

require "date"
require "nokogiri"
require "zip"

# Reads the Legislative Assembly of the Northern Territory's members workbook, "Members First to Fifteenth Assemblies
# (1974 to Current)", linked from https://parliament.nt.gov.au/members/previous-assemblies.
#
# It has a sheet for each Assembly. Row 4 says when the Assembly was elected and until when, such as "Fifth Assembly:
# Elected on 7 March 1987 until 27 October 1990". Below a header row (Member, Electorate Division, From, To, Party
# Affiliation, Remarks) is a row for each member, with dates as Excel day numbers. A row with no member carries more of
# the row above, such as a second date or the rest of a remark.
class NtMembersSpreadsheet
  class Error < StandardError; end

  Row = Struct.new(:assembly, :member, :division, :from, :to, :party, :remarks, keyword_init: true)
  Assembly = Struct.new(:number, :elected, :until, keyword_init: true)

  NS = { "m" => "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
         "r" => "http://schemas.openxmlformats.org/officeDocument/2006/relationships" }.freeze
  # Excel counts days from 30 December 1899.
  EXCEL_EPOCH = Date.new(1899, 12, 30)
  FIELDS = { "A" => :member, "B" => :division, "C" => :from, "D" => :to, "E" => :party, "F" => :remarks }.freeze
  ORDINALS = %w[First Second Third Fourth Fifth Sixth Seventh Eighth Ninth Tenth Eleventh Twelfth Thirteenth Fourteenth
                Fifteenth Sixteenth Seventeenth Eighteenth Nineteenth Twentieth].freeze

  attr_reader :rows, :assemblies

  def initialize(path)
    @rows = []
    @assemblies = []
    Zip::File.open(path) do |zip|
      @strings = shared_strings(zip)
      sheets(zip).each { |name, file| read_sheet(name, Nokogiri::XML(zip.read(file))) }
    end
  rescue Zip::Error => e
    raise Error, "#{path} is not a workbook: #{e.message}"
  end

  def self.date(value)
    return nil if value.to_s.strip.empty?
    return EXCEL_EPOCH + Integer(value, 10) if value.to_s.match?(/\A\d+\z/)

    day, month, year = value.to_s.strip.split("/").map(&:to_i)
    year += year < 50 ? 2000 : 1900 if year < 100
    Date.new(year, month, day)
  rescue ArgumentError, TypeError
    nil
  end

  private

  def shared_strings(zip)
    entry = zip.find_entry("xl/sharedStrings.xml") or return []
    Nokogiri::XML(entry.get_input_stream.read).xpath("//m:si", NS).map { |si| si.xpath(".//m:t", NS).map(&:text).join }
  end

  # Sheet names with their files, in workbook order.
  def sheets(zip)
    targets = Nokogiri::XML(zip.read("xl/_rels/workbook.xml.rels")).xpath("//*[local-name()='Relationship']")
                      .to_h { |rel| [rel["Id"], "xl/#{rel['Target'].delete_prefix('/xl/')}"] }
    Nokogiri::XML(zip.read("xl/workbook.xml")).xpath("//m:sheet", NS).map { |sheet| [sheet["name"].strip, targets.fetch(sheet["r:id"])] }
  end

  def read_sheet(name, document)
    number = name[/\A(\d+)/, 1]&.to_i or return
    header = false
    document.xpath("//m:sheetData/m:row", NS).each do |row|
      cells = cells(row)
      if !header && (title = cells.values.find { |text| text.match?(/Elected on/i) })
        @assemblies << assembly(number, title)
      elsif cells["A"]&.match?(/\AMember\z/i)
        header = true
      elsif header && cells.slice(*FIELDS.keys).any?
        add(number, cells)
      end
    end
  end

  # "Fifth Assembly: Elected on 7 March 1987 until 27 October 1990", or "... until Current".
  def assembly(number, title)
    elected, ended = title.match(/Elected on (.+?) until (.+)\z/i)&.captures
    Assembly.new(number: number, elected: parse(elected), until: parse(ended))
  end

  def parse(text)
    Date.parse(text.to_s)
  rescue Date::Error
    nil
  end

  def add(number, cells)
    values = FIELDS.to_h { |column, field| [field, cells[column].to_s] }
    if values[:member].empty?
      continue(values)
    else
      @rows << Row.new(assembly: number, **values)
    end
  end

  # A row with no member carries more of the row above. A date there is a second date, kept in the remarks.
  def continue(values)
    last = @rows.last or return
    values.each do |field, text|
      next if text.empty?

      if %i[from to].include?(field)
        last.remarks = "#{last.remarks} #{self.class.date(text)&.strftime('%-d/%-m/%Y') || text}".strip
      else
        last[field] = "#{last[field]} #{text}".strip
      end
    end
  end

  def cells(row)
    row.xpath("m:c", NS).each_with_object({}) do |cell, cells|
      value = cell.at_xpath("m:v", NS)&.text || cell.xpath(".//m:t", NS).map(&:text).join
      value = @strings[value.to_i] if cell["t"] == "s" && value
      text = value.to_s.gsub(/[[:space:]]+/, " ").strip
      cells[cell["r"][/\A[A-Z]+/]] = text unless text.empty?
    end
  end
end
