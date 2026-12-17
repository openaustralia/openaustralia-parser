# frozen_string_literal: true

require "date"
require "nokogiri"
require "open3"

# Convert a complete sitting-day PDF to the subset of WA XML the loader reads.
# Keep the original PDF. Never infer a member from an office or a bare surname.
class WaPdfDay
  class Error < StandardError; end

  SPEAKER = /\A((?:HON(?:OURABLE)?|MR|MRS|MS|MISS|DR|SIR)\.? +(?:[[:alpha:].'’-]+ +){0,6}[[:alpha:].'’-]+)( *(?:\([^)]*\) *)?(?:\[[^\]]+\] *)?):\s*(.+)\z/i
  HOUSE = { "lh" => "Legislative Assembly", "uh" => "Legislative Council" }.freeze

  def initialize(date, code)
    @date = date
    @house = HOUSE.fetch(code)
  end

  def extract(bytes)
    raise Error, "Expected a WA PDF" unless bytes.start_with?("%PDF-")

    text, error, status = Open3.capture3("pdftotext", "-enc", "UTF-8", "-", "-", stdin_data: bytes)
    raise Error, "Cannot read WA PDF: #{error}" unless status.success? && error.empty?

    # Some modern volumes have a cover and a blank verso. Check that the
    # second page contains no scanned image before allowing an empty page.
    pages = text.split("\f")
    if pages[1] == "" && pages.first.include?("Parliamentary Debates") && pages[2]&.upcase&.start_with?(@house.upcase)
      images, _, result = Open3.capture3("pdfimages", "-list", "-f", "2", "-l", "2", "-", stdin_data: bytes)
      pages[1] = nil if result.success? && images.lines.size == 2
    end
    convert_pages(pages)
  end

  def convert(text)
    convert_pages(text.split("\f"))
  end

  private

  def convert_pages(pages)
    raise Error, "Missing or unreadable page in WA PDF, check the scan and OCR" if pages.empty? || pages.compact.any? { |page| page.scan(/[[:alpha:]]/).size < 30 || page.include?("�") }

    check_header(pages.first)
    Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
      xml.hansard do
        xml.header do
          xml.date(date: @date.to_s)
          xml.house @house
          xml.reviewStage "published"
        end
        xml.proceeding do
          xml.name "Hansard"
          pages.each_with_index { |page, index| write_page(xml, page, index + 1) if page }
        end
      end
    end.to_xml
  end

  def check_header(page)
    header = page[0, 1500].upcase.gsub(/\b(\d{1,2})(?:ST|ND|RD|TH)\b/, "\\1").tr(",.[]", "    ").split.join(" ")
    stamp = @date.strftime("%-d %B %Y").upcase
    raise Error, "Wrong or missing date for #{@date}" unless header.match?(/\b0?#{stamp}\b/)
    raise Error, "Wrong or missing chamber for #{@house}" unless header.include?(@house.upcase)
    raise Error, "Uncorrected WA PDF" if header.match?(/\b(?:UNCORRECTED|DRAFT|PROOF)\b/)
  end

  # Poppler separates paragraphs with blank lines. Preserve unrecognised
  # paragraphs as procedural text instead of attaching them to the last speaker.
  def write_page(xml, page, number)
    xml.subject do
      xml.name "PDF page #{number}"
      page.split(/\n\s*\n/).each do |paragraph|
        lines = paragraph.lines.map(&:strip).reject(&:empty?)
        lines.slice_before(SPEAKER).each do |group|
          speaker = SPEAKER.match(group.first)
          if speaker
            xml.talker(role: "member") do
              xml.name speaker[1]
              xml.text_ ([speaker[2].strip, speaker[3]] + group.drop(1)).reject(&:empty?).join(" ")
            end
          else
            xml.text_ group.join(" ")
          end
        end
      end
    end
  end
end
