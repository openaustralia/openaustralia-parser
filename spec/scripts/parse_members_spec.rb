# frozen_string_literal: true

# Called from:
#   Capfile:100: run "cd #{current_path}/openaustralia-parser && bundle exec parse-members.rb"
#   README.md (Data updates -> Checking): bundle exec ./parse-members.rb --no-load
#   regression-test/regression_test_parse_members.rb
#
# --no-load skips the perl xml2db.pl database load.
# No HTTP calls — reads from local CSV data files only.
# Output: people.xml, representatives.xml, senators.xml, ministers.xml, divisions.xml
#
# Runs against a small, fixed dataset (spec/fixtures/data-members/), not the
# real data/*.csv - those change for real, unrelated reasons (a by-election,
# someone retiring...) every time someone does a routine data update, which
# used to break this snapshot on every such PR (see openaustralia/openaustralia#967).
# The fixture covers a retired House member, a by-election entrant, and a
# section_15 senator - enough to exercise the interesting code paths in
# lib/people_csv_reader.rb without being real, ever-changing data.

require_relative "../spec_helper"
require_relative "../../parse-members"
require "fileutils"

RSpec.describe "parse-members.rb", :integration do
  let(:script)       { File.expand_path("../../parse-members.rb", __dir__) }
  let(:data_dir)     { File.expand_path("../fixtures/data-members", __dir__) }
  let(:expected_dir) { File.expand_path("../expected/parse-members", __dir__) }
  let(:output_dir)   { File.expand_path("../../tmp/output/parse-members", __dir__) }

  let(:output_files) do
    %w[people.xml representatives.xml senators.xml ministers.xml divisions.xml]
  end

  before { FileUtils.mkdir_p([expected_dir, output_dir]) }
  after  { FileUtils.rm_rf(output_dir) }

  def run_script
    capture_stdout_and_stderr { ParseMembers.new(%W[--no-load --output-dir=#{output_dir} --data-dir=#{data_dir}]).run }
  end

  it "loads without syntax errors" do
    output = `ruby -c #{script} 2>&1`
    expect($CHILD_STATUS.exitstatus).to eq(0)
    expect(output).to match(/Syntax OK/)
  end

  it "exits successfully with --no-load" do
    expect { run_script }.not_to raise_error
  end

  it "prints a message about the skipped perl command when --no-load is passed" do
    output = run_script
    expect(output).to match(/no.load.*disabled|not running|skipping/i)
    expect(output).to match(/xml2db\.pl/)
  end

  it "leaves the published people alone when someone has no permanent id" do
    published = File.join(output_dir, "people.xml")
    File.write(published, "old")
    allow(CSV).to receive(:read).and_call_original
    allow(CSV).to receive(:read).with(/person-guids/, anything).and_return([])
    expect { run_script }.to raise_error(PersonGuids::Error, /federal person 1 has no row/)
    expect(File.read(published)).to eq("old")
  end

  output_files_list = %w[people.xml representatives.xml senators.xml ministers.xml divisions.xml]
  output_files_list.each do |filename|
    it "produces #{filename} matching expected output" do
      run_script
      produced = File.join(output_dir, filename)
      expect(File).to exist(produced), "Expected #{produced} to be created"

      expected = File.join(expected_dir, filename)
      unless File.exist?(expected)
        FileUtils.cp(produced, expected)
        fail "Expected file missing — please review #{expected} and re-run"
      end

      expect(File.read(produced)).to eq(File.read(expected))
    end
  end
end
