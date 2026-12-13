# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../find-state-duplicates"
require "tmpdir"

RSpec.describe StateDuplicates do
  let(:directory) { Dir.mktmpdir }
  let(:federal_people) do
    <<~CSV
      person count,aph id,name,birthday,alt name,,,,,
      1,AAA,Ron Leslie Doyle Boswell,,Ronald Leslie Doyle Boswell,,,,,
      2,BBB,Sam Q Example,,,Samuel Example,,,,
    CSV
  end

  let(:kinds) { described_class.new(data_dir: directory, state: "nsw").matches.to_h { |m| [m.state_id, m.kind] } }

  before do
    FileUtils.mkdir_p(File.join(directory, "nsw"))
    File.write(File.join(directory, "people.csv"), federal_people)
    File.write(File.join(directory, "representatives.csv"), "name,Date of election,Date ceased to be a Member\n")
    File.write(File.join(directory, "senators.csv"), "name,Date of election,Date ceased to be a Member\n")
    File.write(File.join(directory, "person-links.csv"), "person id,state,state id,name\n")
    File.write(File.join(directory, "nsw", "people.csv"), <<~CSV)
      nsw id,title,first name,last name
      1,Mr,Ronald,Boswell
      2,Mr,Samuel,Example
    CSV
    File.write(File.join(directory, "nsw", "members.csv"), <<~CSV)
      member id,nsw id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
      3000011,1,Ronald Boswell,Legislative Assembly,,,1.1.1990,,1.1.1994,
      3000021,2,Samuel Example,Legislative Assembly,,,1.1.1990,,1.1.1994,
    CSV
  end

  after { FileUtils.remove_entry(directory) }

  it "reports the strongest kind over every name, not the first that matches" do
    expect(kinds[1]).to eq("middle name")
  end

  it "reads every alternate name, not only the first alt name column" do
    expect(kinds[2]).to eq("full name")
  end
end
