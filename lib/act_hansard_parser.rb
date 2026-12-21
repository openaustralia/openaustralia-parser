# frozen_string_literal: true

require "date"
require "nokogiri"

# Reads one ACT Legislative Assembly sitting day from the XML that `pdftohtml -xml -i` makes of its Hansard PDF, and
# returns its headings, speeches, procedural text and divisions in order.
#
# The PDFs are Word exports with a fixed layout. Business starts at the day's date in bold Arial at the left margin
# (135), after the cover and contents. Headings are bold Arial at the margin, 21 for a major heading and 18 for a minor
# one. A speech starts with the speaker's name in bold Times at the margin, followed by their electorate or office and
# the time in brackets and a colon, as in "MS LEE (Kurrajong) (10.02):". An interjection names the member in mixed
# case ("Mr Parton:"). Procedural text is in italics, names members in bold, or is a set phrase such as "Question
# resolved in the affirmative.". A division is "The Assembly voted—", a line "Ayes 5   Noes 15", then the names in
# columns, the ayes before the noes.
class ActHansardParser
  LEFT_MARGIN = 165
  # The running header ("Legislative Assembly for the ACT" and the date) and footer ("PROOF  P4217", or a page number).
  BODY_TOP = 75
  BODY_BOTTOM = 1170
  MAJOR_SIZE = 20
  MINOR_SIZE = 18

  DAY = /\A(?:Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day, \d{1,2} [A-Z][a-z]+ \d{4}\z/
  UPPER_NAME = /(?:MR|MS|MRS|MISS|DR|MADAM|THE) [A-Z][A-Z'’-]+(?: [A-Z][A-Z'’-]+)*/
  MIXED_NAME = /(?:Mr|Ms|Mrs|Miss|Dr|Madam|The) [A-Z][A-Za-z'’]*(?:[- ][A-Z][A-Za-z'’]+)*/
  NAME = /\A(?:#{UPPER_NAME}|#{MIXED_NAME})\z/
  # Brackets with at most one level of brackets inside, such as "(Yerrabi—Minister for ... (Closing the Gap))".
  GROUP = /\((?:[^()]|\([^()]*\))*\)/
  LABEL = /\A(?<name>#{UPPER_NAME}|#{MIXED_NAME})\s*(?<groups>(?:#{GROUP}\s*)*)(?:,?\s*(?:by leave|in reply|in closing))?\s*:\s*(?<rest>.*)\z/m
  TIME = /\A\((\d{1,2}[.:]\d{2}(?: [ap]m)?)\)\z/
  OFFICE = /PRESIDING OFFICER|SPEAKER|CLERK|Clerk|Speaker/
  # Paragraphs the Clerk records rather than anyone says.
  QUESTION_OUTCOME = /\AQuestion(?:, as amended,)? (?:put|resolved|agreed|negatived|so resolved)/
  PROCEDURAL = Regexp.union(
    QUESTION_OUTCOME, /\AThe Assembly (?:voted|adjourned|met)/,
    /\ALeave (?:not )?granted/, /\ADebate (?:resumed|\(on motion|interrupted|adjourned)/, /\AMotion (?:\(by|agreed|negatived|withdrawn)/,
    /\ASitting suspended/, /\A[A-Z][a-z]+(?: [a-z]+)? interjecting/,
    /\A(?:Clauses?|Schedules?|Proposed new clauses?|Remainder of bill|Bill|Title|Amendments?|Original question)\b.*(?:agreed to|negatived|withdrawn|taken (?:together|as a whole))/,
    /\A[A-Z][a-z]+ [A-Z][[:alpha:]-]+’s amendments?\b.*(?:agreed to|negatived|withdrawn)/
  )
  # Bold Arial lines in a schedule of amendments that number a clause of a bill, such as "4A New section 5 (4)".
  CLAUSE = /\A\d+[A-Z]* [A-Z]/
  # Bold Arial lines that record the time rather than head anything.
  TIMES = /\A(?:The Assembly (?:met|adjourned)|Sitting suspended)/
  # "Ayes 5   Noes 15" or "Ayes, 5   Noes, 15".
  TALLY = /\AAyes,? (?<ayes>\d+)\s*Noes,? (?<noes>\d+)\z/

  Segment = Struct.new(:page, :top, :left, :width, :bold, :italic, :arial, :points, :text)

  # One printed line: the segments that share a page and a top.
  Line = Struct.new(:page, :top, :left, :segments) do
    def text = squeeze(segments)
    def blank? = text.empty?
    def solid = segments.reject { |s| s.text.match?(/\A[[:space:]]*\z/) }
    def heading_size = solid.any? && solid.all? { |s| s.bold && s.arial } ? solid.map(&:points).max : 0
    def italic? = solid.reject { |s| s.text.strip.match?(/\A[[:punct:]]+\z/) }.all?(&:italic)
    def right = solid.map { |s| s.left + s.width }.max
    # The bold Times words the line starts with, such as a speaker's name.
    def bold_prefix = squeeze(segments.drop_while { |s| s.text.strip.empty? }.take_while { |s| s.bold && !s.arial })
    def bold_name? = solid.any? { |s| s.bold && !s.arial && s.text.gsub(/\s+/, " ").strip.match?(NAME) }

    private

    def squeeze(segments) = clean(segments.map(&:text).join).gsub(/[[:space:]]+/, " ").strip

    # Word joiners and ligatures such as "ﬃ" from the PDF.
    def clean(text) = text.delete("\u200B\u2060\uFEFF\u00AD").gsub(/[\uFB00-\uFB06]/) { |c| c.unicode_normalize(:nfkc) }
  end

  class Error < StandardError; end

  def initialize(xml)
    document = Nokogiri::XML(xml) { |config| config.strict.nonet }
    @lines = lines(segments(document))
  rescue Nokogiri::XML::SyntaxError => e
    raise Error, "Invalid Hansard XML: #{e.message}"
  end

  # Each item is a hash with a :type of :major, :minor, :speech, :procedural or :division.
  def items(date: nil)
    @items = []
    @paragraph = nil
    @speech = nil
    index = start
    raise Error, "Printed sitting date does not match #{date}" if date && Date.parse(@lines[index].text) != date

    index += 1
    index = read(index) while index < @lines.size
    flush
    @items.each { |item| item.delete(:open) }
    chair(@items)
  end

  private

  def segments(doc)
    fonts = doc.xpath("//fontspec").to_h { |f| [f["id"], [f["family"].to_s.include?("Arial"), f["size"].to_i]] }
    doc.xpath("//page").flat_map do |page|
      number = page["number"].to_i
      page.xpath("text").filter_map do |t|
        top = t["top"].to_i
        next if top < BODY_TOP || top > BODY_BOTTOM

        arial, size = fonts.fetch(t["font"], [false, 0])
        Segment.new(number, top, t["left"].to_i, t["width"].to_i, !t.at_xpath(".//b").nil?, !t.at_xpath(".//i").nil?, arial, size, t.text)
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

  # The day starts at its date, in bold at the left margin; the contents put it in the middle of the page.
  def start
    # Early volumes use bold Times and centre the date on both the
    # contents and opening pages. Only the latter precedes the first speech.
    @lines.index { |l| l.left < LEFT_MARGIN && l.heading_size >= MINOR_SIZE && l.text.match?(DAY) } ||
      @lines.take_while { |line| !line.bold_prefix.match?(/\A(?:MR|MRS|MS|MADAM|THE|DR) /) }
            .rindex { |line| line.text.match?(DAY) && line.solid.all? { |segment| segment.bold && !segment.arial } } ||
      raise(Error, "No start of business found")
  end

  # Reads the line at index, and returns the index of the next line to read.
  def read(index)
    line = @lines[index]
    if line.blank?
      flush
    elsif line.left < LEFT_MARGIN && line.heading_size >= MINOR_SIZE && !line.text.match?(TIMES) && !line.text.match?(CLAUSE)
      heading(line, line.heading_size >= MAJOR_SIZE ? :major : :minor)
    elsif line.left < LEFT_MARGIN && line.solid.all?(&:bold) && line.text.match?(/\A[A-Z][A-Z ’'—-]+\z/) && !line.text.match?(NAME)
      heading(line, :major)
    elsif line.text.start_with?("The Assembly voted")
      flush
      add_text(line.text, procedural: true)
      return division(index + 1)
    elsif line.left < LEFT_MARGIN && line.bold_prefix.match?(NAME) && line.text.match?(/\) took the chair\b/i)
      add_text(line.text, procedural: true)
    elsif line.left < LEFT_MARGIN && line.bold_prefix.delete_suffix(":").match?(NAME) && !line.bold_prefix.match?(/['’]s\z/)
      return label(index)
    else
      # An amendment on a continuation line can still be part of the Chair's question.
      procedural = @paragraph.nil? ? procedural?(line) || line.text.match?(PROCEDURAL) : line.text.match?(QUESTION_OUTCOME)
      add_text(line.text, procedural: line.bold_name? || procedural)
    end
    index + 1
  end

  def procedural?(line)
    (line.left < LEFT_MARGIN && line.italic?) || line.heading_size.positive?
  end

  # A heading that wraps onto a second line joins the one before: the line before ends with a dash or reaches the
  # right margin, or this one starts in lower case or with a number. Two headings in a row are listed separately.
  def heading(line, type)
    flush
    @speech = nil
    text = line.text
    last = @items.last
    if last && last[:type] == type && last[:open] && wraps?(last, text)
      last[:text] = last[:text].end_with?("—") ? "#{last[:text]}#{text}" : "#{last[:text]} #{text}"
      last[:right] = line.right
    else
      @items.last&.delete(:open)
      @items << { type: type, text: text, open: true, right: line.right }
    end
  end

  def wraps?(last, text)
    last[:text].end_with?("—") || text.match?(/\A[[:lower:][:digit:](]/) || (last[:right] > 740 && !text.include?("—"))
  end

  # A speaker's label, which may run over several lines to its colon. Anything else starting
  # with a bold name, such as "Ms Cheyne presented the following papers:", is procedural.
  def label(index)
    text = @lines[index].text
    last = index
    until (match = speech_label(text)) || !(following = @lines[last + 1]) || following.blank? || last - index >= 5
      last += 1
      text = "#{text} #{following.text}"
    end
    unless match
      first = @lines[index]
      if first.text.match?(/\), by leave, presented the following papers?:\z/)
        add_text(first.text, procedural: true)
        return index + 1
      end
      raise Error, "Unreadable label on page #{first.page}: #{text[0, 120]}" if first.text.delete_prefix(first.bold_prefix).lstrip.start_with?("(", ":")

      add_text(first.text, procedural: true)
      return index + 1
    end
    start_speech(match)
    add_text(match[:rest])
    last + 1
  end

  # Keep exceptions anchored to a printed speaker and a recognisable start of speech.
  def speech_label(text)
    LABEL.match(text) ||
      LABEL.match(text.sub(/(\A#{UPPER_NAME} ?\([^()]+) (\(\d{1,2}[.:]\d\d\):)/, '\1) \2')) ||
      LABEL.match(text.sub(/(\), by leave), I /, '\1: I ')) ||
      LABEL.match(text.sub(/(\A#{UPPER_NAME} \([A-Za-z]+\)) I /, '\1: I '))
  end

  def start_speech(match)
    flush
    @items.last&.delete(:open)
    groups = match[:groups].scan(GROUP).map(&:strip)
    time = groups.filter_map { |g| g[TIME, 1] }.first
    role = groups.grep_v(TIME).join(" ")
    name = match[:name]
    kind = if role.start_with?("(in reply") then "answer"
           elsif name.match?(/\A#{MIXED_NAME}\z/) && !name.match?(OFFICE) then "interjection"
           else
             "speech"
           end
    label = match[0][0, match[0].length - match[:rest].length].strip
    @speech = { type: :speech, kind: kind, label: label, name: name.gsub(/\s+/, " "), role: role, time: time, paragraphs: [] }.compact
    @items << @speech
  end

  # Reads the tally and the names under it, and returns the index of the line after them.
  def division(index)
    flush
    index += 1 while @lines[index]&.blank?
    index = skip_repeated_intro(index)
    return totals_only(index) if totals_only?(index)

    tally = @lines[index] && TALLY.match(@lines[index].text)
    raise Error, "No tally after a division on page #{@lines[index - 1].page}" unless tally

    ayes = Integer(tally[:ayes])
    noes = Integer(tally[:noes])
    names = []
    index += 1
    while (line = @lines[index])
      break if names.size >= ayes + noes && !voter_row?(line)

      division_cells(line, @lines[index + 1]).each do |s|
        # Two names a column apart can come as one piece of text, where they are placed by their share of its width.
        s.text.rstrip.to_enum(:scan, /\S+(?: \S+)*/).each do
          name = Regexp.last_match(0)
          raise Error, "Not a name in the division on page #{line.page}: #{name}" unless name.match?(/\A[A-Z][[:alpha:]'’-]+(?: [A-Z][[:alpha:]'’-]+)+\z/)

          names << [s.left + (s.width * Regexp.last_match.begin(0) / s.text.rstrip.length), name]
        end
      end
      index += 1
    end
    @items.last&.delete(:open)
    @items << { type: :division, **columns(names, ayes, noes, @lines[index - 1].page) }
    @speech = nil
    index
  end

  def skip_repeated_intro(index)
    return index unless @lines[index]&.text&.match?(/\AThe Assembly voted[—.]?\z/)

    index += 1
    index += 1 while @lines[index]&.blank?
    index
  end

  # Some proofs print only the two totals. Preserve them without inventing a roll call.
  def totals_only?(index)
    return false unless @lines[index]&.text&.match?(/\AAyes: \d+\z/) &&
                        @lines[index + 1]&.text&.match?(/\ANoes: \d+\z/)

    @lines.drop(index + 2).find { |line| !line.blank? }&.text&.start_with?("Question resolved")
  end

  def totals_only(index)
    @speech = nil
    add_text(@lines[index].text, procedural: true)
    add_text(@lines[index + 1].text, procedural: true)
    flush
    index + 2
  end

  # The printed total is a check, not a delimiter. A further row may contain only one voter.
  def voter_row?(line)
    !line.blank? && line.bold_prefix.empty? && line.solid.all? do |cell|
      cell.text.strip.split(/\s{2,}/).all? { |name| name.match?(/\A[A-Z][[:alpha:]'’-]+(?: [A-Z][[:alpha:]'’-]+)+\z/) }
    end
  end

  # Poppler sometimes separates a hyphen or wraps a compound surname within a column.
  def division_cells(line, following)
    cells = line.solid
    cells.each_cons(3) do |first, dash, last|
      next unless dash.text.strip == "‑" && last.text.strip.match?(/\A[A-Z][a-z]+/)

      suffix, rest = last.text.strip.split(/\s{2,}/, 2)
      first.text = "#{first.text.strip}-#{suffix}"
      dash.text = ""
      if rest
        offset = last.width * last.text.index(rest) / last.text.length
        last.left += offset
        last.width -= offset
      end
      last.text = rest.to_s
    end
    line.solid.each { |cell| join_wrapped_name(cell, following) }
  end

  def join_wrapped_name(cell, following)
    return unless following && cell.page == following.page

    part = following.solid.find { |other| other.left == cell.left }
    return unless part

    name = cell.text.strip
    rest = part.text.strip
    if name.match?(/\A[A-Z][a-z]+\z/) && rest.match?(/\A[A-Z][a-z]+-[A-Z][a-z]+\z/)
      cell.text = "#{name} #{rest}"
    elsif name.end_with?("-") && rest.match?(/\A[A-Z][a-z]+\z/)
      cell.text = name + rest
    else
      return
    end
    part.text = ""
  end

  # The names are in columns, the ayes first: find the columns that hold exactly as many names as the tally says.
  def columns(names, ayes, noes, page)
    lefts = names.map(&:first).uniq.sort.chunk_while { |a, b| b - a < 20 }.map(&:last)
    split = lefts.find { |left| names.count { |l, _| l <= left } == ayes }
    split = -1 if split.nil? && ayes.zero?
    raise Error, "The division on page #{page} doesn't add up to #{ayes} ayes and #{noes} noes" if split.nil? || names.size != ayes + noes

    columns = names.each_with_index.sort_by { |(left, _), n| [lefts.index { |l| left <= l }, n] }.map(&:first)
    { ayes: columns.select { |l, _| l <= split }.map(&:last), noes: columns.reject { |l, _| l <= split }.map(&:last) }
  end

  def add_text(text, procedural: false)
    return if text.empty?

    # Poppler can omit the blank line between a speech and the Clerk's next entry.
    flush if procedural && @paragraph && !@paragraph[:procedural]
    @paragraph ||= { text: +"", procedural: procedural }
    paragraph = @paragraph[:text]
    # A word broken at the end of a line, such as "back-to-" and "school", or a dash, joins without a space.
    paragraph << " " unless paragraph.empty? || paragraph.match?(/(?:[[:alnum:]]-|—)\z/)
    paragraph << text
  end

  def flush
    paragraph = @paragraph
    @paragraph = nil
    return if paragraph.nil? || paragraph[:text].strip.empty?

    if @speech.nil? || (paragraph[:procedural] && @speech[:type] != :procedural)
      @items.last&.delete(:open)
      @speech = { type: :procedural, paragraphs: [] }
      @items << @speech
    end
    @speech[:paragraphs] << paragraph[:text].strip
  end

  # "MR SPEAKER" is the member the day names in brackets after it, as "MR SPEAKER (Mr Hanson)", when it names only one.
  # The Deputy and Assistant Speakers change through the day, so they are only who their own label names.
  def chair(items)
    speeches = items.select { |item| item[:type] == :speech && item[:name].match?(OFFICE) }
    speeches.each { |item| item[:chair] = item[:role][/\A\((#{MIXED_NAME})\)\z/o, 1] }
    speakers = speeches.select { |item| item[:name].match?(/\A(?:MR|MADAM) SPEAKER\z/) }
    names = speakers.filter_map { |item| item[:chair] }.uniq
    speakers.each { |item| item[:chair] ||= names.first } if names.size == 1
    items.each { |item| item.delete(:right) }
    speeches.each { |item| item.delete(:chair) unless item[:chair] }
    items
  end
end
