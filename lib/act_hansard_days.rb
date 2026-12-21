# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "nokogiri"
require "open3"
require_relative "act_hansard_parser"
require_relative "act_speakers"

# Turns an ACT Hansard PDF that fetch-act.rb saved into its sitting day's folder, under
# act_legislative_assembly_debates/, holding event.json (the day's details and source) and day.xml (its headings,
# speeches, procedural text and divisions, with each speaker's act id where one fits).
#
# The folder is written whole each time, so a final Weekly Hansard replaces the proof of the same day.
class ActHansardDays
  HOUSE_FOLDER = "act_legislative_assembly_debates"
  LICENCE = "CC BY-NC-ND 4.0"
  RIGHTS = "ACT Legislative Assembly"

  # pdf: the saved PDF; url: where it came from; index: the year's page that links it.
  Day = Struct.new(:date, :draft, :pdf, :url, :index, keyword_init: true)

  class Error < StandardError; end

  # pdftohtml makes the XML ActHansardParser reads from a PDF; it is passed in so specs need no PDFs.
  def initialize(output_dir:, speakers:, pdftohtml: method(:pdftohtml))
    @output_dir = output_dir
    @speakers = speakers
    @pdftohtml = pdftohtml
  end

  # Writes one day's folder, and returns the names it couldn't match to a member, with how often each came.
  def write(day)
    items = ActHansardParser.new(@pdftohtml.call(day.pdf)).items(date: day.date)
    raise Error, "No business found for #{day.date}" unless items.any? { |item| %i[speech procedural division].include?(item[:type]) }

    unmatched = Hash.new(0)
    document = build(day, items, unmatched)
    folder = File.join(@output_dir, HOUSE_FOLDER, day.date.iso8601)
    backup = "#{folder}.old"
    File.rename(backup, folder) if !File.exist?(folder) && File.directory?(backup)
    metadata = File.join(folder, "event.json")
    raise Error, "Refusing to replace a published day with a proof" if day.draft && File.file?(metadata) && JSON.parse(File.read(metadata))["draft"] == false

    staging = "#{folder}.tmp"
    FileUtils.rm_rf(staging)
    FileUtils.mkdir_p(staging)
    File.write(File.join(staging, "day.xml"), document.to_xml)
    File.write(File.join(staging, "event.json"), "#{JSON.pretty_generate(event(day))}\n")
    replace_day(staging, folder)
    unmatched
  end

  private

  def replace_day(staging, folder)
    backup = "#{folder}.old"
    FileUtils.rm_rf(backup) if File.directory?(folder)
    begin
      File.rename(folder, backup) if File.directory?(folder)
      File.rename(staging, folder)
    ensure
      File.rename(backup, folder) if !File.exist?(folder) && File.directory?(backup)
    end
    FileUtils.rm_rf(backup)
  end

  def pdftohtml(pdf)
    out, err, status = Open3.capture3("pdftohtml", "-xml", "-i", "-q", "-nodrm", "-stdout", pdf)
    raise Error, "pdftohtml failed on #{File.basename(pdf)}: #{err.strip}" unless status.success?

    out
  end

  def event(day)
    { date: day.date.iso8601, draft: day.draft, pdf: day.url, index: day.index, licence: LICENCE, rights: RIGHTS }
  end

  def build(day, items, unmatched)
    Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
      xml.day(date: day.date.iso8601, draft: day.draft) do
        items.each { |item| item(xml, item, day.date, unmatched) }
      end
    end
  end

  def item(xml, item, date, unmatched)
    case item[:type]
    when :major, :minor
      xml.send(item[:type], item[:text])
    when :procedural
      xml.procedural { paragraphs(xml, item) }
    when :division
      xml.division do
        xml.ayes { item[:ayes].each { |name| member(xml, name, date, unmatched) } }
        xml.noes { item[:noes].each { |name| member(xml, name, date, unmatched) } }
      end
    when :speech
      speech(xml, item, date, unmatched)
    end
  end

  def speech(xml, item, date, unmatched)
    attributes = item.slice(:kind, :label, :name, :role, :time).reject { |_, value| value.to_s.empty? }
    id = @speakers.find(item[:name], date, role: item[:role].to_s, chair: item[:chair])
    attributes[:actid] = id if id
    who = item[:chair] || item[:name]
    unmatched[who] += 1 if id.nil? && !who.match?(ActSpeakers::OFFICE)
    xml.speech(attributes) { paragraphs(xml, item) }
  end

  def member(xml, name, date, unmatched)
    id = @speakers.find(name, date)
    unmatched[name] += 1 unless id
    id ? xml.member(name, actid: id) : xml.member(name)
  end

  def paragraphs(xml, item) = item[:paragraphs].each { |text| xml.p(text) }
end
