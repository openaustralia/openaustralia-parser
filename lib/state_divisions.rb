# frozen_string_literal: true

require "nokogiri"

# Numbers one chamber's divisions on one day from 1, and finds the ones to check by hand.
class StateDivisions
  # chamber: the state and chamber, such as "nt.assembly".
  def initialize(chamber, date)
    @chamber = chamber
    @date = date
    @count = 0
  end

  # The next division's id and number.
  def next_attributes
    @count += 1
    { id: "au.org.openaustralia.#{@chamber}.division.#{@date.iso8601}.#{@count}", number: @count }
  end

  # The names listed more than once in a day's divisions, a message for each division.
  def self.repeats(day)
    day.xpath("//division[@id]").filter_map do |division|
      names = division.xpath(".//member").map(&:text).tally.select { |_, times| times > 1 }.keys
      "#{division['id']} lists #{names.join(', ')} more than once" if names.any?
    end
  end

  # The ids that no longer mean the same division, now that a day has been parsed again.
  def self.changes(before, after)
    after = by_id(after)
    by_id(before).filter_map do |id, old|
      new = after[id]
      next "#{id} is gone" unless new

      changed = old.keys.reject { |key| old[key] == new[key] }
      "#{id} has different #{changed.join(' and ')}" if changed.any?
    end
  end

  def self.by_id(day)
    day.xpath("//division[@id]").to_h do |division|
      votes = %w[ayes noes].map { |side| division.xpath("#{side}/member").map(&:text).sort }
      [division["id"], { "votes" => votes, "result" => division["result"] }]
    end
  end
  private_class_method :by_id
end
