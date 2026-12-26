# frozen_string_literal: true

require "spec_helper"
require "csv"
require "date"

RSpec.describe "Tasmanian archival members" do # rubocop:disable RSpec/DescribeClass
  let(:members) { CSV.read("data/tas/members.csv", headers: true) }

  it "retains the Crown Council and both chambers at the first bicameral sitting" do
    expect(members["date of election"]).to include("3.12.1825")
    opening = Date.new(1856, 12, 2)
    present = members.select do |row|
      finish = row["date ceased to be a member"]
      Date.strptime(row["date of election"], "%d.%m.%Y") <= opening &&
        (!finish || Date.strptime(finish, "%d.%m.%Y") >= opening)
    end
    expect(present.map { |row| row["chamber"] }.tally).to eq("House of Assembly" => 30, "Legislative Council" => 15)
  end

  it "distinguishes Watchorn's annulled Huon election from his later return" do
    terms = members.select { |row| row["name"] == "John Watchorn" }
    expect(terms.map { |row| row.values_at("date of election", "reason") }).to eq(
      [["25.6.1881", "declared_void"], ["29.4.1882", "died"]]
    )
  end

  it "omits Aird and Lohrey from the ceremonies that explicitly excluded them" do
    events = CSV.read("data/tas/swearing-in.csv", headers: true)
    { "11.9.1979" => "Michael Aird", "15.6.1982" => "Andrew Barnard Keith Lohrey" }.each do |date, name|
      ids = events.find { |row| row["date"] == date }["member ids"].split
      expect(ids.size).to eq(34)
      expect(members.select { |row| ids.include?(row["member id"]) }.map { |row| row["name"] }).not_to include(name)
    end
  end

  it "uses the dates reported by the Clerk for Lowrie and Shaw" do
    events = CSV.read("data/tas/swearing-in.csv", headers: true)
    july_record = events.select { |row| row["source"].include?("15%20July%201980") }
    expect(july_record.map { |row| row.values_at("date", "member ids") }).to eq(
      [["2.6.1980", "9005372"], ["3.6.1980", "9000012"], ["15.7.1980", "9001742"]]
    )
  end
end
