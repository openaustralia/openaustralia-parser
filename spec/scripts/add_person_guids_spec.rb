# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../add-person-guids"
require "tmpdir"

RSpec.describe AddPersonGuids do
  let(:directory) { Dir.mktmpdir }
  let(:guids) { PersonGuids.new(directory) }

  before do
    write("people.csv", "person count,aph id,name,birthday,alt name,,", "", "1,AAA,Pat Placeholder,,,,", "# A comment,,,,,,", "2,BBB,Sam Specimen,,,,")
    StateDuplicates::ID_OFFSETS.each_key { |state| write("#{state}/people.csv", "#{state} id,title,first name,last name,dob") }
    write("nsw/people.csv", "nsw id,title,first name,last name,dob", "7,Mr,Pat,Placeholder")
    write("vic/people.csv", "vic id,title,first name,last name,dob", "8,Mr,Pat,Placeholder")
    write("person-guids.csv", "guid,parliament,id,name")
    write("person-guid-redirects.csv", "old guid,new guid")
    link
  end

  after { FileUtils.remove_entry(directory) }

  def write(file, *lines)
    path = File.join(directory, file)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#{lines.join("\n")}\n")
  end

  def link(*rows)
    write("person-links.csv", "person id,state,state id,name,source", *rows)
  end

  def run
    capture_stdout_and_stderr { described_class.new(directory).run }
  end

  def add_guids(*rows)
    write("person-guids.csv", "guid,parliament,id,name", "guid-sam,federal,2,Sam Specimen", *rows)
  end

  it "gives linked people one new id, and everyone else their own" do
    link("10001,NSW,7,Pat Placeholder,")
    run
    expect(guids.fetch("NSW", 7)).to eq(guids.fetch("federal", 1))
    expect(guids.guids.values.uniq).to match_array(Array.new(3) { match(/\Aau\.org\.openaustralia\.person\.\h{8}(-\h{4}){3}-\h{12}\z/) })
  end

  it "changes nothing when run again" do
    run
    expect { run }.not_to(change { File.read(File.join(directory, "person-guids.csv")) })
  end

  it "gives a state member who enters federal parliament the id they have" do
    add_guids("guid-nsw,NSW,7,Pat Placeholder", "guid-vic,VIC,8,Pat Placeholder")
    link("10001,NSW,7,Pat Placeholder,")
    run
    expect(guids.fetch("federal", 1)).to eq("guid-nsw")
    expect(guids.redirects).to eq({})
  end

  it "keeps the id of the person linked to, and records the one it replaced" do
    add_guids("guid-pat,federal,1,Pat Placeholder", "guid-nsw,NSW,7,Pat Placeholder", "guid-vic,VIC,8,Pat Placeholder")
    link("3000007,VIC,8,Pat Placeholder,")
    run
    expect(guids.fetch("VIC", 8)).to eq("guid-nsw")
    expect(guids.redirects).to eq("guid-vic" => "guid-nsw")
  end

  it "points an earlier replacement at the id still in use" do
    add_guids("guid-pat,federal,1,Pat Placeholder", "guid-nsw,NSW,7,Pat Placeholder", "guid-nsw,VIC,8,Pat Placeholder")
    write("person-guid-redirects.csv", "old guid,new guid", "guid-vic,guid-nsw")
    link("10001,NSW,7,Pat Placeholder,", "10001,VIC,8,Pat Placeholder,")
    run
    expect(guids.guids.values.uniq).to contain_exactly("guid-pat", "guid-sam")
    expect(guids.redirects).to eq("guid-vic" => "guid-pat", "guid-nsw" => "guid-pat")
  end

  {
    "people who share an id without a link" => [["guid-pat,federal,1,Pat Placeholder", "guid-pat,NSW,7,Pat Placeholder"], /federal 1 Pat Placeholder, NSW 7 Pat Placeholder share guid-pat/],
    "someone who is in no people.csv" => [["guid-gone,NSW,99,No One"], /in no people.csv: NSW 99/]
  }.each do |problem, (rows, message)|
    it "stops at #{problem}, leaving the file alone" do
      add_guids(*rows)
      expect { expect { run }.to raise_error(PersonGuids::Error, message) }.not_to(change { File.read(File.join(directory, "person-guids.csv")) })
    end
  end
end
