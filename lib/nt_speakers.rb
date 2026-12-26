# frozen_string_literal: true

require "csv"
require "date"

# Finds the Northern Territory member a Hansard name means on a day, from data/nt/members.csv.
#
# Hansard prints members by surname ("Mr PAECH", "J DAVIS", "Mx McNAMARA"), so a name is the member of that surname in
# office on the day, or the one whose division is in the label's brackets when two share it. "Madam SPEAKER" is the
# Speaker who took the Chair that day.
class NtSpeakers
  TITLES = /\A(?:Madam|Mr|Mrs|Ms|Miss|Dr|Mx|The|[A-Z])\s+/

  Period = Struct.new(:nt_id, :surname, :division, :from, :to, keyword_init: true)

  def initialize(members_csv)
    @periods = CSV.read(members_csv, headers: true).map do |row|
      Period.new(nt_id: Integer(row["nt id"]), surname: self.class.surname(row["name"]), division: row["electorate"],
                 from: date(row["date of election"]), to: date(row["date ceased to be a member"]) || Date.new(9999))
    end
  end

  def self.surname(name) = name.split.last.tr("’", "'").upcase

  # The member's nt id, or nil when no one, or more than one, fits.
  def find(name, date, role: "", chair: nil)
    return nil if name.nil?

    bare = name.sub(TITLES, "")
    bare = chair if bare == "SPEAKER" && chair
    in_office = @periods.select { |p| p.surname == self.class.surname(bare) && p.from <= date && date <= p.to }
    in_office = in_office.select { |p| role.include?("(#{p.division})") } if in_office.size > 1
    in_office.map(&:nt_id).uniq.then { |ids| ids.size == 1 ? ids.first : nil }
  end

  private

  def date(text)
    text.to_s.strip.empty? ? nil : Date.strptime(text, "%d.%m.%Y")
  end
end
