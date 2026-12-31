# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../add-person-guids"

# Reads the real data files. If one of these fails, run add-person-guids.rb and commit the result.
RSpec.describe "data/person-guids.csv" do # rubocop:disable RSpec/DescribeClass
  let(:data) { File.expand_path("../../data", __dir__) }
  let(:listed) { CSV.read(File.join(data, "person-guids.csv"), headers: true) }
  let(:people) { AddPersonGuids.new(data).rows }
  let(:redirects) { CSV.read(File.join(data, "person-guid-redirects.csv"), headers: true) }

  it "lists everyone in the people.csv files once, with the name they have there" do
    expected = people.map { |person| [person.parliament, person.id.to_s, person.name] }
    actual = listed.map { |row| row.values_at("parliament", "id", "name") }
    expect("missing" => expected - actual, "unknown" => actual - expected).to eq("missing" => [], "unknown" => [])
    expect(actual.tally.select { |_, count| count > 1 }).to eq({})
  end

  it "gives linked people one id" do
    expect(people.group_by(&:person_id).values.select { |same_person| same_person.map(&:guid).uniq.size > 1 }.map(&:to_s)).to eq([])
  end

  it "gives people who aren't linked different ids" do
    expect(people.group_by(&:guid).values.select { |same_guid| same_guid.map(&:person_id).uniq.size > 1 }.map(&:to_s)).to eq([])
  end

  it "writes every id in full" do
    format = /\Aau\.org\.openaustralia\.person\.\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/
    expect((listed["guid"] + redirects["old guid"]).grep_v(format)).to eq([])
  end

  it "replaces each id once, with one that is in use" do
    expect(redirects["old guid"].tally.select { |_, count| count > 1 }).to eq({})
    expect(redirects["old guid"] & listed["guid"]).to eq([])
    expect(redirects["new guid"] - listed["guid"]).to eq([])
  end
end
