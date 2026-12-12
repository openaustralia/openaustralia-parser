# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "nsw_member_names"

RSpec.describe NswMemberNames do
  let(:directory) { Dir.mktmpdir }
  let(:api) do
    {
      "23" => { "Id" => 23, "Title" => "The Hon.", "FirstName" => "Shelley Elizabeth", "Preferred" => "Shelley", "LastName" => "Hancock" },
      "50" => { "Id" => 50, "Title" => "", "FirstName" => "Alex Jordan", "Preferred" => nil, "LastName" => "Example" }
    }
  end
  let(:names) { described_class.new(directory: directory, lookup: ->(id) { api[id] }, delay: 0) }

  before do
    File.write(File.join(directory, "people.csv"), <<~CSV)
      nsw id,title,first name,last name
      3,The Hon,Peter,Primrose
      23,,,
      50,,,
      99,,,
    CSV
    File.write(File.join(directory, "members.csv"), <<~CSV)
      member id,nsw id,name,chamber
      3000032,3,Peter Primrose,Legislative Council
      3000231,23,,Legislative Assembly
      3000501,50,,Legislative Assembly
    CSV
  end

  after { FileUtils.remove_entry(directory) }

  def read(file) = File.read(File.join(directory, file))

  it "fills blank people with the preferred name and the title without its full stop" do
    names.fill
    expect(read("people.csv")).to include("23,The Hon,Shelley,Hancock\n", "50,,Alex,Example\n", "3,The Hon,Peter,Primrose\n")
  end

  it "fills the blank names in members.csv" do
    names.fill
    expect(read("members.csv")).to include("3000231,23,Shelley Hancock,", "3000501,50,Alex Example,")
  end

  it "reports what it filled and the ids the API has no name for" do
    expect(names.fill).to eq(filled: { "23" => "The Hon Shelley Hancock", "50" => "Alex Example" }, missing: ["99"])
  end

  it "changes nothing on a dry run" do
    before = read("people.csv")
    names.fill(dry_run: true)
    expect(read("people.csv")).to eq(before)
  end

  it "never asks about a person who already has a name" do
    asked = []
    described_class.new(directory: directory, lookup: ->(id) { asked.push(id) && nil }, delay: 0).fill
    expect(asked).to eq(%w[23 50 99])
  end

  it "finishes the membership names when an earlier run saved people.csv and stopped" do
    File.write(File.join(directory, "people.csv"), "nsw id,title,first name,last name\n23,The Hon,Shelley,Hancock\n")
    File.write(File.join(directory, "members.csv"), "member id,nsw id,name,chamber\n3000231,23,,Legislative Assembly\n")
    expect(names.fill).to eq(filled: {}, missing: [])
    expect(read("members.csv")).to include("3000231,23,Shelley Hancock,")
  end
end
