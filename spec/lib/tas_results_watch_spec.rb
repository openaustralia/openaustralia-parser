# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "tas_results_watch"

RSpec.describe TasResultsWatch do
  subject(:watch) { described_class.new(known: known, delay: 0, logger: Logger.new(nil), getter: pages) }

  let(:directory) { Dir.mktmpdir }
  let(:known) { File.join(directory, "tec-results.txt") }
  let(:hoa) { "https://www.tec.tas.gov.au/house-of-assembly/Recounts/Results/2025/Lyons-recount-2503041936.pdf" }
  let(:lc) { "https://www.tec.tas.gov.au/legislative-council/elections-2026/results/huon/index.html" }
  let(:pages) do
    lambda do |url|
      case url
      when /house-of-assembly/
        %(<a href="Recounts/Results/2025/Lyons-recount-2503041936.pdf">Lyons</a> <a href="Divisions.html">Divisions</a>
          <a href="../info/Publications/index.html#election_reports">Reports</a>)
      when /Summary/ then %(<a href="../../elections-2026/results/huon/index.html?t=1">Huon</a>)
      else %(<a href="Previous_Elections/Index.html">Previous elections</a><a href="#{lc}">Huon</a>)
      end
    end
  end

  after { FileUtils.remove_entry(directory) }

  it "finds only election and recount results, without their query" do
    expect(watch.new_results).to eq([hoa, lc])
  end

  it "reports nothing once the results are remembered" do
    watch.remember
    expect(described_class.new(known: known, delay: 0, getter: pages).new_results).to eq([])
  end

  it "does not forget a result that dropped off the index" do
    File.write(known, "https://www.tec.tas.gov.au/old-result.pdf\n")
    watch.remember
    expect(File.readlines(known, chomp: true)).to contain_exactly(hoa, lc, "https://www.tec.tas.gov.au/old-result.pdf")
  end

  it "fails without changing the baseline if a page stops returning results" do
    File.write(known, hoa)
    broken = described_class.new(known: known, getter: ->(url) { url.include?("Summary") ? "<html>Unavailable</html>" : pages.call(url) })
    expect { broken.remember }.to raise_error(described_class::Error, /No result links/)
    expect(File.read(known)).to eq(hoa)
  end

  it "preserves the baseline if replacing it fails" do
    File.write(known, hoa)
    allow(File).to receive(:rename).with(anything, known).and_raise(Errno::EIO)
    expect { watch.remember }.to raise_error(Errno::EIO)
    expect(File.read(known)).to eq(hoa)
    expect(Dir.children(directory)).to eq(["tec-results.txt"])
  end

  it "reports a result added since" do
    File.write(known, "#{hoa}\n")
    expect(watch.new_results).to eq([lc])
  end
end
