# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../parse-nt"

RSpec.describe ParseNt do
  let(:days) { instance_double(NtHansardDays) }
  let(:final) { NtHansardDays::Day.new(date: Date.new(2024, 10, 1), draft: false) }
  let(:draft) { NtHansardDays::Day.new(date: Date.new(2024, 10, 2), draft: true) }
  let(:later) { NtHansardDays::Day.new(date: Date.new(2024, 10, 3), draft: false) }

  def run(*args) = described_class.new(args).run

  before do
    allow(NtSpeakers).to receive(:new).with("data/nt/members.csv").and_return(instance_double(NtSpeakers))
    allow(NtHansardDays).to receive(:new).and_return(days)
    allow(days).to receive_messages(days: [final, draft, later], write: {})
  end

  it "shows the usage without a PDF folder" do
    expect { run }.to raise_error(SystemExit).and output(/Usage: parse-nt.rb/).to_stderr
  end

  it "writes each day under the output folder" do
    expect { run("--output-dir=out", "pdfs") }.to output("2024-10-01\n2024-10-02 draft\n2024-10-03\n").to_stdout
    expect(NtHansardDays).to have_received(:new).with(hash_including(pdf_dir: "pdfs", output_dir: "out"))
  end

  it "writes only the days between --from and --to" do
    expect { run("--from=2024-10-02", "--to=2024-10-02", "pdfs") }.to output("2024-10-02 draft\n").to_stdout
  end

  it "lists the speakers it couldn't match" do
    allow(days).to receive(:write).with(final).and_return({ "MEMBER for Mulka" => 2 })
    expect { run("--to=2024-10-01", "pdfs") }.to output("2024-10-01 (not matched: MEMBER for Mulka 2)\n").to_stdout
  end

  it "keeps a final day over its draft" do
    allow(days).to receive(:write).with(draft).and_return(nil)
    expect { run("--from=2024-10-02", "--to=2024-10-02", "pdfs") }
      .to output("2024-10-02 draft: kept the final day already saved\n").to_stdout
  end

  it "goes on past a day that fails, then exits 1" do
    allow(days).to receive(:write).with(draft).and_raise(NtHansardDays::Error, "pdftohtml failed on draft.pdf")
    expect { run("pdfs") }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      .and output("2024-10-01\n2024-10-03\n").to_stdout
      .and output("2024-10-02: pdftohtml failed on draft.pdf\n").to_stderr
  end
end
