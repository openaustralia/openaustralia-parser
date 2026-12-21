# frozen_string_literal: true

require "spec_helper"
require "csv"
require_relative "../../find-state-duplicates"

# Each state's folder under data, and where twfy starts its person ids.
PERSON_LINK_STATES = StateDuplicates::ID_OFFSETS.filter_map do |folder, offset|
  [folder.upcase, [folder, offset]] if File.file?(File.expand_path("../../data/#{folder}/people.csv", __dir__))
end.to_h.freeze

RSpec.describe "data/person-links.csv" do # rubocop:disable RSpec/DescribeClass
  let(:data) { File.expand_path("../../data", __dir__) }
  let(:links) { CSV.read(File.join(data, "person-links.csv"), headers: true) }
  let(:federal_ids) { CSV.read(File.join(data, "people.csv"), headers: true).map { |row| (10_000 + row["person count"].to_i).to_s } }
  let(:people) do
    PERSON_LINK_STATES.to_h do |state, (folder, _)|
      [state, CSV.read(File.join(data, folder, "people.csv"), headers: true).to_h { |row| [row["#{folder} id"], row] }]
    end
  end
  let(:state_person_ids) do
    PERSON_LINK_STATES.flat_map { |state, (_, offset)| people[state].keys.map { |id| (offset + id.to_i).to_s } }
  end

  it "names a state this file knows" do
    expect(links.map { |row| row["state"] }.uniq - PERSON_LINK_STATES.keys).to eq([])
  end

  it "points each row at a federal person or a state person" do
    expect(links.map { |row| row["person id"] } - federal_ids - state_person_ids).to eq([])
  end

  it "names each state person once" do
    expect(links.map { |row| row.values_at("state", "state id") }.tally.select { |_, count| count > 1 }).to eq({})
  end

  PERSON_LINK_STATES.each_key do |state|
    describe "with #{state} rows" do
      def rows_for(links, state)
        links.select { |row| row["state"] == state }
      end

      it "links each to a person in the #{state} files" do
        expect(rows_for(links, state).map { |row| row["state id"] } - people[state].keys).to eq([])
      end

      it "writes the name the #{state} files have" do
        expect(rows_for(links, state).reject { |row| row["name"] == people[state][row["state id"]].values_at("first name", "last name").join(" ") }).to eq([])
      end
    end
  end
end
