# frozen_string_literal: true

require "spec_helper"
require "csv"

RSpec.describe "data/person-links.csv" do # rubocop:disable RSpec/DescribeClass
  let(:data) { File.expand_path("../../data", __dir__) }
  let(:links) { CSV.read(File.join(data, "person-links.csv"), headers: true) }
  let(:nsw_people) { CSV.read(File.join(data, "nsw/people.csv"), headers: true).to_h { |row| [row["nsw id"], row] } }
  let(:federal_ids) { CSV.read(File.join(data, "people.csv"), headers: true).to_h { |row| [(10_000 + row["person count"].to_i).to_s, row] } }
  let(:nsw_links) { links.select { |row| row["state"] == "NSW" } }

  it "names a state this file knows" do
    expect(links.map { |row| row["state"] }.uniq - ["NSW"]).to eq([])
  end

  it "links each NSW row to a person in the NSW files" do
    expect(nsw_links.map { |row| row["state id"] } - nsw_people.keys).to eq([])
  end

  it "points each NSW row at a federal person or an NSW person" do
    nsw_built = nsw_people.keys.map { |id| (3_000_000 + id.to_i).to_s }
    expect(nsw_links.map { |row| row["person id"] } - federal_ids.keys - nsw_built).to eq([])
  end

  it "writes the name the NSW files have for each NSW row" do
    expect(nsw_links.reject { |row| row["name"] == "#{nsw_people[row['state id']]['first name']} #{nsw_people[row['state id']]['last name']}" }).to eq([])
  end

  it "names each state person once" do
    expect(links.map { |row| row.values_at("state", "state id") }.tally.select { |_, count| count > 1 }).to eq({})
  end
end
