# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require_relative "builder_alpha_attributes"
require_relative "date_with_future"
require_relative "people_xml_writer"
require_relative "person_guids"

# Writes one state's people, members and electorates as XML, in the shape of the federal files, from data/<state>.
class StateMembersXML
  class Error < StandardError; end

  # The names twfy uses in addresses for each chamber.
  CHAMBERS = { "Legislative Assembly" => "assembly", "House of Assembly" => "assembly", "Legislative Council" => "council" }.freeze
  # What twfy stores when a start date isn't known.
  UNKNOWN_START = Date.new(1000, 1, 1)

  Term = Struct.new(:id, :person_id, :house, :title, :first_name, :last_name, :electorate, :party, :from, :to, :from_why, :to_why, :guid, keyword_init: true) do
    def gid = "uk.org.publicwhip/member/#{id}"
    def current?(today = Date.today) = (from..to).cover?(today)
  end

  # id_offset: where the state's person ids start, such as 3000000 for NSW.
  def initialize(state:, id_offset:, data_dir:)
    @state = state
    @id_offset = id_offset
    @data_dir = data_dir
  end

  def write(directory)
    # Builds everything first, so a mistake in the data leaves the published files alone.
    files = { "people.xml" => people_xml, "members.xml" => members_xml, "divisions.xml" => divisions_xml }
    FileUtils.mkdir_p(directory)
    # Swaps in finished files, so nobody downloads a half-written one.
    files.each { |name, xml| File.write(File.join(directory, "#{name}.tmp"), xml) }
    files.each_key { |name| File.rename(File.join(directory, "#{name}.tmp"), File.join(directory, name)) }
  end

  def terms
    @terms ||= rows("#{@state}/members.csv").map { |row, line| term(row, "#{@state}/members.csv line #{line}") }
  end

  def people_xml
    document(:people) do |x|
      terms.group_by(&:person_id).sort.each do |person_id, person_terms|
        latest = person_terms.max_by(&:from)
        x.person(id: "uk.org.publicwhip/person/#{person_id}", latestname: "#{latest.first_name} #{latest.last_name}".strip, guid: latest.guid) do
          guids.write_redirects(x, latest.guid)
          person_terms.sort_by(&:from).each { |t| x.office(t.current? ? { id: t.gid, current: "yes" } : { id: t.gid }) }
        end
      end
    end
  end

  def members_xml
    document(:members) do |x|
      terms.each do |t|
        x.member(id: t.gid, house: t.house, title: t.title, firstname: t.first_name, lastname: t.last_name, division: t.electorate,
                 party: t.party, fromdate: t.from, todate: t.to, fromwhy: t.from_why, towhy: t.to_why)
      end
    end
  end

  # Like the federal ids, these count through the list, so they can change when an electorate is added.
  def divisions_xml
    electorates = terms.reject { |t| t.electorate.empty? }.map { |t| [t.house, t.electorate] }.uniq
    document(:divisions) do |x|
      electorates.each.with_index(1) do |(house, name), index|
        x.division(id: "uk.org.publicwhip/cons/#{@id_offset + index}", house: house, fromdate: UNKNOWN_START, todate: DateWithFuture.future) do
          x.name(text: name)
        end
      end
    end
  end

  private

  def term(row, where)
    state_id = row["#{@state} id"].to_i
    person = people[state_id] || raise(Error, "#{where}: #{@state} id #{state_id} is not in people.csv")
    check_name(row["name"], person, state_id, where)
    chamber = CHAMBERS[row["chamber"]] || raise(Error, "#{where}: unknown chamber '#{row['chamber']}'")
    from = date(row["date of election"], where) || UNKNOWN_START
    ended = date(row["date ceased to be a member"], where)
    to = ended || DateWithFuture.future
    warn "WARNING: #{where}: #{row['name']} ends before it starts" if to < from

    Term.new(id: Integer(row["member id"], 10), person_id: links.fetch(state_id, @id_offset + state_id), house: "#{@state}_#{chamber}",
             title: person["title"].to_s, first_name: person["first name"].to_s, last_name: person["last name"].to_s,
             electorate: row["electorate"].to_s, party: row["party"].to_s, from: from, to: to,
             from_why: PeopleXMLWriter.limit_from_why(row["type of election"]),
             to_why: ended.nil? && row["reason"].to_s.empty? ? "still_in_office" : PeopleXMLWriter.limit_to_why(row["reason"]),
             guid: guids.fetch(@state.upcase, state_id))
  end

  # The name is only there for people reading the file, but it catches a mistyped id, as twfy's StateMembersCsv does.
  def check_name(written, person, state_id, where)
    expected = "#{person['first name']} #{person['last name']}".strip
    return if written.to_s.downcase == expected.downcase

    raise Error, "#{where}: the name '#{written}' is not #{@state} id #{state_id}'s name in people.csv, '#{expected}'"
  end

  def people
    @people ||= rows("#{@state}/people.csv").to_h { |row, _| [row["#{@state} id"].to_i, row] }
  end

  # The person id of each member who is also someone in another parliament.
  def links
    @links ||= rows("person-links.csv").filter_map { |row, _| [row["state id"].to_i, row["person id"].to_i] if row["state"] == @state.upcase }.to_h
  end

  def guids
    @guids ||= PersonGuids.new(@data_dir)
  end

  def date(text, where)
    return if text.to_s.empty?
    raise Error, "#{where}: '#{text}' is not a d.m.yyyy date" unless text.match?(/\A\d{1,2}\.\d{1,2}\.\d{4}\z/)

    Date.strptime(text, "%d.%m.%Y")
  rescue Date::Error
    raise Error, "#{where}: '#{text}' is not a real date"
  end

  # Each row with its line number.
  def rows(name)
    CSV.read(File.join(@data_dir, name), headers: true, encoding: "UTF-8").each.with_index(2).to_a
  end

  def document(root, &block)
    x = Builder::XmlMarkup.new(indent: 1)
    x.instruct!
    x.tag!(root) { block.call(x) }
    x.target!
  end
end
