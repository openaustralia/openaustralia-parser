# frozen_string_literal: true

require "csv"
require "open3"
require "tmpdir"
require "spec_helper"

RSpec.describe "ACT historical sources" do # rubocop:disable RSpec/DescribeClass
  it "loads Gazette helpers without parsing command line arguments" do
    code = 'require_relative "historical/act/extract_act_gazettes"; puts ARGV'
    output, status = Open3.capture2e(RbConfig.ruby, "-e", code, "--", "--ocr")
    expect(status).to be_success, output
    expect(output.strip).to eq("--ocr")
  end

  def records(name)
    CSV.read("historical/act/#{name}.csv", headers: true)
  end

  it "includes the 19 Advisory Councils and keeps appointments separate" do
    rows = records("advisory-council")
    expect(rows["Council"].map(&:to_i).uniq.sort).to eq((1..19).to_a)
    expect(rows["Entry"].count("election")).to eq(89)
    expect(rows["Mandate source"]).to all(start_with("https://"))
  end

  it "identifies 18 directly elected mandates in each advisory Assembly" do
    elections = records("advisory-assemblies").reject { |row| row["First marker basis"] == "replacement" }
    expect(elections.map { |row| row["Poll year"] }.tally).to eq("1974" => 18, "1979" => 18, "1982" => 18)
  end

  it "restricts Gazette filenames to the issue for the named year" do
    records("gazettes").each do |row|
      expect(row["issue"]).to match(/\A#{row['year']}[A-Z]+\d+\z/)
      expect(Integer(row["page"])).to be_positive
    end
  end

  it "retries damaged issues and continues after a failed download without losing previous text" do
    Dir.mktmpdir do |folder|
      File.write(File.join(folder, "1929GN14.pdf"), "%PDF-truncated")
      File.write(File.join(folder, "1929GN14-p2.txt"), "previous text")
      File.write(File.join(folder, "1929GN41.pdf"), "%PDF-ok")
      commands = {
        "pdfinfo" => 'echo "Pages: 1"',
        "curl" => 'echo "retry failed" >&2; exit 1',
        "pdftotext" => 'echo "other page"'
      }
      commands.each do |name, command|
        path = File.join(folder, name)
        File.write(path, "#!/bin/sh\n#{command}\n")
        File.chmod(0o755, path)
      end
      script = File.expand_path("../../historical/act/extract_act_gazettes.rb", __dir__)
      output, status = Open3.capture2e({ "PATH" => folder }, RbConfig.ruby, script, folder, "1929")
      expect(status).not_to be_success
      expect(output).to include("1929GN14", "retry failed", "1929GN41-p1.txt")
      expect(File.read(File.join(folder, "1929GN14-p2.txt"))).to eq("previous text")
      expect(File.read(File.join(folder, "1929GN41-p1.txt")).strip).to eq("other page")
    end
  end
end
