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

    # Empty text can mean a blank verso or a scanned page. Only skip a
    # page if Poppler renders a complete, entirely white greyscale image.
    pages = pages_from(text)
    pages.each_with_index do |page, index|
      next if index.zero? || !page.strip.empty?

      pages[index] = nil if blank_page?(bytes, index + 1)
    end
    convert_pages(pages)
  end

  def convert(text)
    convert_pages(pages_from(text))
  end

  private

  # Poppler terminates each page with a form feed. Remove exactly one
  # terminator so a final image-only page still reaches validation.
  def pages_from(text)
    text.delete_suffix("\f").split("\f", -1)
  end

  def blank_page?(bytes, number)
    image, error, status = Open3.capture3("pdftoppm", "-gray", "-singlefile", "-f", number.to_s, "-l", number.to_s,
                                          "-r", "150", "-", stdin_data: bytes, binmode: true)
    return false unless status.success? && error.empty?

    header = image.match(/\AP5\n(\d+) (\d+)\n255\n/n)
    return false unless header

    pixels = header[1].to_i * header[2].to_i
    pixels.positive? && image.bytesize == header.end(0) + pixels && image.count("\xFF".b) == pixels
  end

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
