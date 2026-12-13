# frozen_string_literal: true

require "nokogiri"

# Reads one Northern Territory Legislative Assembly sitting day from the XML that `pdftohtml -xml -i` makes of its
# Hansard PDF, and returns its headings, speeches, procedural text and divisions in order.
#
# The PDFs are Word exports with a fixed layout: speaker labels are bold at the left margin (108), headings are bold
# and centred, capitals for a major heading and mixed case for a minor one, and division lists put the ayes at 129
# and the noes at 270.
class NtHansardParser
  LEFT_MARGIN = 115
  NOES_COLUMN = 250
  # The running header and the page number.
  BODY_TOP = 75
  BODY_BOTTOM = 1170

  TITLE = /(?:Madam|Mr|Mrs|Ms|Miss|Dr|Mx|The|His Honour the|Her Honour the)/
  NAME = /[A-Z][A-Za-z'’\- ]*?[A-Z]{2,}[A-Za-z'’-]*|Members|A member|Honourable members/
  ROLE = /(?<role>(?:\([^)]*\)\s*)*)/
  SPEAKER = /\A(?<title>#{TITLE})?\s*(?<name>#{NAME}):?\s*#{ROLE}:\z/
  # An interjection's name is in mixed case, such as "Mr Paech:".
  INTERJECTION = /\A(?<title>Madam|Mr|Mrs|Ms|Miss|Dr|Mx|[A-Z])\.?\s?(?<name>(?![A-Za-z'’-]*[A-Z]{2})[A-Z][A-Za-z'’-]*)\s*#{ROLE}:\z/
  # A bold line at the margin starting like this is a speaker's label, not a heading.
  LABEL_START = /\A(?:#{TITLE}|[A-Z])\s|\A(?:Members|A member|Honourable members):/
  # "Mr KERLE to MINISTER for HEALTH", "Mr YOUNG to the TREASURER" or "Mr HOWE for MINISTER for MINING and ENERGY".
  QUESTION = /\A(?<asker>(?:#{TITLE}|[A-Z]) \S+) (?:to|for) (?:the )?(?<to>[A-Z]{3,}\b.*)\z/

  Segment = Struct.new(:page, :top, :left, :bold, :text)

  # One printed line: the segments that share a page and a top.
  Line = Struct.new(:page, :top, :left, :segments) do
    def text = squeeze(segments)
    def blank? = text.empty?
    def bold? = segments.reject { |s| s.text.match?(/\A[[:space:]]*\z/) }.all?(&:bold)
    def bold_prefix = squeeze(segments.take_while { |s| s.bold || s.text.match?(/\A[[:space:]]*\z/) })
    def rest = squeeze(segments.drop_while { |s| s.bold || s.text.match?(/\A[[:space:]]*\z/) })

    private

    def squeeze(segments) = segments.map(&:text).join.gsub(/[[:space:]]+/, " ").strip
  end

  class Error < StandardError; end

  # The surname of the Speaker who took the Chair, or nil when the day doesn't say.
  attr_reader :chair

  def initialize(xml)
    @lines = lines(segments(Nokogiri::XML(xml)))
    @chair = @lines.lazy.filter_map { |l| l.text[/\A(?:Madam|Mr) Speaker (\S+) took the Chair/, 1] }.first
  end

  # Each item is a hash with a :type of :major, :minor, :speech, :procedural or :division.
  def items
    @items = []
    @paragraph = +""
    @label = +""
    @speech = nil
    index = start
    index = read(index) while index < @lines.size
    flush
    @items.each { |item| item.delete(:open) }
  end

  private

  def segments(doc)
    doc.xpath("//page").flat_map do |page|
      number = page["number"].to_i
      page.xpath("text").filter_map do |t|
        top = t["top"].to_i
        next if top < BODY_TOP || top > BODY_BOTTOM

        Segment.new(number, top, t["left"].to_i, !t.at_xpath(".//b").nil?, t.text)
      end
    end
  end

  def lines(segments)
    segments.sort_by { |s| [s.page, s.top, s.left] }.each_with_object([]) do |s, out|
      last = out.last
      if last && last.page == s.page && (last.top - s.top).abs <= 3
        last.segments << s
        last.segments.sort_by!(&:left)
      else
        out << Line.new(s.page, s.top, s.left, [s])
      end
    end
  end

  # The day starts when the Speaker takes the Chair; a draft that doesn't say so starts at its first heading.
  def start
    @lines.index { |l| l.text =~ /took the Chair/ } ||
      @lines.index { |l| l.page > 1 && l.bold? && l.left > LEFT_MARGIN && l.text == l.text.upcase && l.text =~ /[A-Z]{3}/ } ||
      raise(Error, "No start of business found")
  end

  # Reads the line at index, and returns the index of the next line to read.
  def read(index)
    line = @lines[index]
    if line.blank?
      flush
    elsif line.bold? && (line.left > LEFT_MARGIN || heading_at_margin?(line))
      heading(line.text)
    elsif line.text.start_with?("The Assembly divided:")
      return division(index + 1)
    elsif line.bold? && @label.empty? && (question = QUESTION.match(line.text))
      return question(question, index)
    elsif line.bold? && @label.empty? && line.text == "ANSWER"
      start_speech(kind: "answer", label: "ANSWER", portfolio: @answer_to)
    elsif !line.bold_prefix.empty?
      label(line)
    else
      add_text(line.text)
    end
    index + 1
  end

  def heading_at_margin?(line)
    @label.empty? && !line.text.end_with?(":") && line.text !~ LABEL_START && line.text !~ QUESTION && line.text != "ANSWER"
  end

  # A heading that wraps onto a second line joins the one before, when nothing came between.
  def heading(text)
    flush
    @speech = nil
    type = text == text.upcase ? :major : :minor
    last = @items.last
    if last && last[:type] == type && last[:open]
      last[:text] = "#{last[:text]} #{text}"
    else
      @items.last&.delete(:open)
      @items << { type: type, text: text, open: true }
    end
  end

  def question(match, index)
    flush
    to = match[:to]
    while (following = @lines[index + 1]) && !following.blank? && following.bold? && following.left <= LEFT_MARGIN &&
          !following.text.end_with?(":") && following.text != "ANSWER"
      to = "#{to} #{following.text}"
      index += 1
    end
    @answer_to = to.split(" referred to ").last
    asker = SPEAKER.match("#{match[:asker]}:")
    start_speech(kind: "question", label: "#{match[:asker]} to #{to}", name: asker && name(asker), to: to)
    index + 1
  end

  def label(line)
    @label << " " << line.bold_prefix
    text = @label.strip.gsub(/\s+/, " ")
    if text.end_with?(":")
      @label = +""
      if (interjection = INTERJECTION.match(text))
        start_speech(kind: "interjection", label: text, name: "#{interjection[:title]} #{interjection[:name].upcase}",
                     role: interjection[:role].strip)
      else
        speaker = SPEAKER.match(text)
        start_speech(kind: "speech", label: text, name: speaker && name(speaker), role: speaker && speaker[:role].strip)
      end
      add_text(line.rest)
    elsif !line.bold?
      # Bold words starting a line of speech, not a label.
      @label = +""
      add_text(line.text)
    end
  end

  def name(match) = "#{match[:title]} #{match[:name]}".strip

  def division(index)
    flush
    ayes = []
    noes = []
    while (line = @lines[index]) && (line.blank? || line.segments.all? { |s| s.left >= 120 } || line.text =~ /\A(Ayes|Noes)/)
      line.segments.each do |s|
        name = s.text.strip
        next if name.empty? || name =~ /\A(Ayes|Noes) \d+/

        (s.left < NOES_COLUMN ? ayes : noes) << name
      end
      index += 1
    end
    @items.last&.delete(:open)
    @items << { type: :division, ayes: ayes, noes: noes }
    @speech = nil
    index
  end

  def start_speech(**details)
    flush
    @items.last&.delete(:open)
    @speech = { type: :speech, **details, paragraphs: [] }
    @items << @speech
  end

  def add_text(text)
    return if text.empty?

    # A compound word broken at the end of a line, such as "back-to-" and "school", joins without a space.
    @paragraph = if @paragraph.match?(/[[:alnum:]]-\z/)
                   "#{@paragraph}#{text}"
                 elsif @paragraph.empty?
                   +text
                 else
                   "#{@paragraph} #{text}"
                 end
  end

  def flush
    paragraph = @paragraph.strip
    @paragraph = +""
    return if paragraph.empty?

    unless @speech
      @items.last&.delete(:open)
      @speech = { type: :procedural, paragraphs: [] }
      @items << @speech
    end
    @speech[:paragraphs] << paragraph
  end
end
