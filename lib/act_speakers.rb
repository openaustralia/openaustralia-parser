# frozen_string_literal: true

require "csv"
require "date"

# Finds the ACT member a Hansard name means on a day, from data/act/people.csv and data/act/members.csv.
#
# Hansard labels a speech with the member's title and surname ("MS LEE", "Mr Parton"), and lists a division by first
# name and surname ("Elizabeth Lee"). A name is the member of that surname in the Assembly on the day. When two share
# it, the title, first name or electorate has to tell them apart, or no one is found. "MR SPEAKER" and the other
# presiding officers are the member the label names in brackets, passed as chair.
class ActSpeakers
  TITLE = /\A(?<title>Mr|Mrs|Ms|Miss|Dr|Madam)\s+(?<surname>.+)\z/i
  OFFICE = /PRESIDING OFFICER|SPEAKER|CLERK/i

  Period = Struct.new(:act_id, :title, :first_name, :surname, :electorate, :from, :to, keyword_init: true)

  def initialize(members_csv, people_csv = File.join(File.dirname(members_csv), "people.csv"))
    people = CSV.read(people_csv, headers: true).to_h { |row| [Integer(row["act id"]), row] }
    @periods = CSV.read(members_csv, headers: true).reject { |row| row["member id"].to_s.start_with?("#") }.map do |row|
      person = people.fetch(Integer(row["act id"])) { raise ArgumentError, "act id #{row['act id']} is not in #{people_csv}" }
      Period.new(act_id: Integer(row["act id"]), title: key(person["title"]), first_name: key(person["first name"]),
                 surname: key(person["last name"]), electorate: row["electorate"].to_s,
                 from: date(row["date of election"]), to: date(row["date ceased to be a member"]) || Date.new(9999))
    end
  end

  # The member's act id, or nil when no one, or more than one, fits.
  def find(name, date, role: "", chair: nil)
    return nil if name.nil?
    return chair && find(chair, date) if name.match?(OFFICE)

    in_office = @periods.select { |p| date.between?(p.from, p.to) }
    candidates = if (titled = TITLE.match(name))
                   narrow(in_office.select { |p| p.surname == key(titled[:surname]) }) do |p|
                     [p.title == key(titled[:title]), role.start_with?("(#{p.electorate}")]
                   end
                 else
                   first, surname = name.split(/\s+/, 2)
                   narrow(in_office.select { |p| p.surname == key(surname) }) { |p| [p.first_name == key(first), p.first_name[0] == key(first)[0]] }
                 end
    candidates.map(&:act_id).uniq.then { |ids| ids.size == 1 ? ids.first : nil }
  end

  private

  # Keeps the candidates that pass each test in turn, while more than one is left and some pass.
  def narrow(candidates)
    return candidates if candidates.size < 2

    tests = candidates.to_h { |p| [p, yield(p)] }
    tests.values.first.size.times do |n|
      passing = candidates.select { |p| tests[p][n] }
      candidates = passing unless passing.empty?
      break if candidates.size < 2
    end
    candidates
  end

  def key(text) = text.to_s.strip.tr("’", "'").upcase

  def date(text)
    text.to_s.strip.empty? ? nil : Date.strptime(text, "%d.%m.%Y")
  end
end
