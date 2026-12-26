# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../build-nt-members"
require "tmpdir"

RSpec.describe BuildNtMembers do
  let(:directory) { Dir.mktmpdir }
  let(:spreadsheet) { instance_double(NtMembersSpreadsheet) }
  let(:period) { NtMembersBuilder::Period.new }
  let(:people) { [NtMembersBuilder::Person.new(id: 1, periods: [period, period]), NtMembersBuilder::Person.new(id: 2, periods: [period])] }
  let(:builder) { instance_double(NtMembersBuilder, people: people, review: [{}]) }

  def run(*args) = described_class.new(args).run

  before do
    allow(NtMembersSpreadsheet).to receive(:new).with("members.xlsx").and_return(spreadsheet)
    allow(NtMembersBuilder).to receive(:new).and_return(builder)
    allow(NtMembersBuilder).to receive(:write)
  end

  after { FileUtils.rm_rf(directory) }

  it "shows the usage without a workbook" do
    expect { run }.to raise_error(SystemExit).and output(/Usage: build-nt-members.rb/).to_stderr
  end

  it "writes the files and counts what it built" do
    expect { run("--output-dir=#{directory}", "members.xlsx") }
      .to output("2 people, 3 periods, 1 to review, in #{directory}\n").to_stdout
    expect(NtMembersBuilder).to have_received(:write).with(directory, people, [{}])
  end

  it "keeps the ids already in people.csv" do
    File.write(File.join(directory, "people.csv"), "nt id,title,first name,last name\n6000001,,Alex,Example\n")
    expect { run("--output-dir=#{directory}", "members.xlsx") }.to output.to_stdout
    expect(NtMembersBuilder).to have_received(:new)
      .with(spreadsheet, existing_people: [{ "nt id" => "6000001", "title" => nil, "first name" => "Alex", "last name" => "Example" }])
  end
end
