# frozen_string_literal: true

require "spec_helper"
require "csv"

RSpec.describe "data/nsw-federal.csv" do # rubocop:disable RSpec/DescribeClass
  let(:data) { File.expand_path("../../data", __dir__) }
  let(:links) { CSV.read(File.join(data, "nsw-federal.csv"), headers: true) }
  let(:nsw_people) { CSV.read(File.join(data, "nsw/people.csv"), headers: true) }
  let(:federal_people) { CSV.read(File.join(data, "people.csv"), headers: true) }

  it "links each row to a person in the NSW files" do
    expect(links.map { |row| row["nsw id"] } - nsw_people.map { |row| row["nsw id"] }).to eq([])
  end

  it "links each row to a federal person count" do
    expect(links.map { |row| row["person count"] } - federal_people.map { |row| row["person count"] }).to eq([])
  end

  it "gives each row the APH id the federal file has for that person" do
    federal = federal_people.to_h { |row| [row["person count"], row["aph id"]] }
    expect(links.reject { |row| federal[row["person count"]] == row["aph id"] }).to eq([])
  end

  it "names each NSW person once" do
    expect(links.map { |row| row["nsw id"] }.tally.select { |_, count| count > 1 }).to eq({})
  end

  it "names each federal person once" do
    expect(links.map { |row| row["person count"] }.tally.select { |_, count| count > 1 }).to eq({})
  end
end
