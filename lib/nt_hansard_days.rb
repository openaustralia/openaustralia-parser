# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "nokogiri"
require "open3"
require "uri"
require_relative "nt_hansard_parser"
require_relative "nt_speakers"
require_relative "state_divisions"

# Turns the Hansard PDFs fetch-nt-pdfs.rb saved from Territory Stories into one folder per sitting day, under
# nt_legislative_assembly_debates/, holding event.json (the day's details and source) and day.xml (its headings,
# speeches, procedural text and divisions, with each speaker's nt id where one fits, and each division's id and result).
#
# A day published in its final form ("Debates and Questions") replaces its draft ("Draft Daily Hansard").
class NtHansardDays
  HOUSE_FOLDER = "nt_legislative_assembly_debates"
  STORAGE = "https://ntdl-territorystories.s3.amazonaws.com/"
  FINAL = "Debates and Questions"
  DRAFT = "Draft Daily Hansard"
  # fetch-nt-pdfs.rb accepts a record whose Use names this licence but gives no License link.
  CC_BY = "https://creativecommons.org/licenses/by/4.0/"
  CC_BY_USE = "Attribution International 4.0 (CC BY 4.0)"

  Day = Struct.new(:date, :draft, :record, :pdf, keyword_init: true)

  class Error < StandardError; end

  # pdftohtml makes the XML NtHansardParser reads from a PDF; it is passed in so specs need no PDFs.
  def initialize(pdf_dir:, output_dir:, speakers:, pdftohtml: method(:pdftohtml))
    @pdf_dir = pdf_dir
    @output_dir = output_dir
    @speakers = speakers
    @pdftohtml = pdftohtml
  end

  # The sitting days among the saved records, oldest first, each in its final form where there is one.
  def days
    Dir.glob(File.join(@pdf_dir, "[0-9]*.json")).filter_map { |path| day(path) }
       .group_by(&:date).map { |_, versions| versions.min_by { |d| d.draft ? 1 : 0 } }
       .sort_by(&:date)
  end

  # Writes one day's folder, and returns the names it couldn't match to a member, or nil when it kept a saved final day
  # rather than write a draft over it.
  def write(day)
    folder = File.join(@output_dir, HOUSE_FOLDER, day.date.iso8601)
    return if day.draft && final?(folder)

    parser = NtHansardParser.new(@pdftohtml.call(day.pdf))
    unmatched = Hash.new(0)
    document = build(day, parser.items, parser.chair, unmatched)
    check_divisions(File.join(folder, "day.xml"), document.doc)
    files = { "day.xml" => document.to_xml,
              "event.json" => "#{JSON.pretty_generate(event(day))}\n" }
    FileUtils.mkdir_p(folder)
    files.each { |name, content| File.write(File.join(folder, "#{name}.tmp"), content) }
    files.each_key { |name| File.rename(File.join(folder, "#{name}.tmp"), File.join(folder, name)) }
    unmatched
  end

  private

  def day(path)
    record = JSON.parse(File.read(path))
    title = record["title"].to_s
    return unless title.start_with?(FINAL, DRAFT)

    pdf = path.sub(/\.json\z/, ".pdf")
    raise Error, "#{File.basename(path)}: its PDF was not saved" unless File.exist?(pdf)

    Day.new(date: Date.iso8601(record.fetch("start_date")[0, 10]), draft: title.start_with?(DRAFT), record: record, pdf: pdf)
  end

  def final?(folder)
    file = File.join(folder, "event.json")
    File.exist?(file) && JSON.parse(File.read(file))["draft"] == false
  end

  def pdftohtml(pdf)
    out, err, status = Open3.capture3("pdftohtml", "-xml", "-i", "-q", "-nodrm", "-stdout", pdf)
    raise Error, "pdftohtml failed on #{File.basename(pdf)}: #{err.strip}" unless status.success?

    out
  end

  def event(day)
    record = day.record
    metadata = JSON.parse(record.fetch("metadata", "{}"))
    {
      date: day.date.iso8601,
      draft: day.draft,
      title: record["title"],
      handle: record["handle"],
      pdf: STORAGE + record.fetch("pdfpath").split("/").map { |part| URI.encode_www_form_component(part).gsub("+", "%20") }.join("/"),
      rights: metadata["Copyright owner"],
      licence: metadata["License"] || ([CC_BY] if metadata["Use"] == [CC_BY_USE])
    }
  end

  def build(day, items, chair, unmatched)
    divisions = StateDivisions.new("nt.assembly", day.date)
    items.each_cons(2) { |item, following| item[:result] = result(following) if item[:type] == :division }
    items.each { |item| item[:attributes] = divisions.next_attributes.merge(result: item[:result]).compact if item[:type] == :division }
    Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
      xml.day(date: day.date.iso8601, draft: day.draft) do
        items.each { |item| item(xml, item, day.date, chair, unmatched) }
      end
    end
  end

  def item(xml, item, date, chair, unmatched)
    case item[:type]
    when :major, :minor
      xml.send(item[:type], item[:text])
    when :procedural
      xml.procedural { paragraphs(xml, item) }
    when :division
      check_totals(item, date)
      xml.division(item[:attributes]) do
        xml.ayes { item[:ayes].each { |name| member(xml, name, date, chair, unmatched) } }
        xml.noes { item[:noes].each { |name| member(xml, name, date, chair, unmatched) } }
      end
    when :speech
      speech(xml, item, date, chair, unmatched)
    end
  end

  # What Hansard prints under a division, such as "Motion agreed to; Bill read a third time."
  def result(item)
    return unless item[:type] == :procedural

    item[:paragraphs].filter_map { |text| text[/\A[^.]*\bagreed to\b[^.]*\./] }.first
  end

  def check_divisions(saved, document)
    messages = StateDivisions.repeats(document)
    messages += StateDivisions.changes(Nokogiri::XML(File.read(saved)), document) if File.exist?(saved)
    messages.each { |message| warn "WARNING: #{message}" }
  end

  def check_totals(item, date)
    listed = item.slice(:ayes, :noes).transform_values(&:size)
    return if listed == item[:totals]

    warn "WARNING: #{date}: a division lists #{listed[:ayes]} ayes and #{listed[:noes]} noes, " \
         "but its totals are #{item[:totals][:ayes]} and #{item[:totals][:noes]}"
  end

  def speech(xml, item, date, chair, unmatched)
    attributes = { kind: item[:kind], label: item[:label] }
    attributes[:name] = item[:name] if item[:name]
    attributes[:role] = item[:role] if item[:role].to_s != ""
    attributes[:to] = item[:to] if item[:to]
    attributes[:portfolio] = item[:portfolio] if item[:portfolio]
    id = @speakers.find(item[:name], date, role: item[:role].to_s, chair: chair)
    attributes[:ntid] = id if id
    unmatched[item[:name]] += 1 if item[:name] && id.nil? && !office?(item[:name])
    xml.speech(attributes) { paragraphs(xml, item) }
  end

  def member(xml, name, date, chair, unmatched)
    id = @speakers.find(name, date, chair: chair)
    unmatched[name] += 1 unless id
    id ? xml.member(name, ntid: id) : xml.member(name)
  end

  def paragraphs(xml, item) = item[:paragraphs].each { |text| xml.p(text) }

  # Names that are an office, not a member: the Speaker when the day doesn't say who, the Clerks and so on.
  def office?(name) = name.match?(/SPEAKER|CLERK|CHAIR|ADMINISTRATOR|\A(?:Members|A member|Honourable members)\z/)
end
