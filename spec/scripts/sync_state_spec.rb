# frozen_string_literal: true

require "spec_helper"
require_relative "../../sync-state"

RSpec.describe SyncState do
  let(:script) { described_class.new("vic", "root", "artisan") }

  before do
    allow(Open3).to receive(:capture2).and_return(["{}", instance_double(Process::Status, success?: true)])
    allow(StateBackfill).to receive(:new).and_return(instance_double(StateBackfill))
    allow(StateListings).to receive(:new).and_return(instance_double(StateListings, scan: 0))
  end

  def run_with(values)
    unset = %w[STATE_FROM STATE_TO STATE_BY_HAND STATE_BACKFILL_LIMIT]
    stub_const("ENV", ENV.to_h.except(*unset).merge("DRY_RUN" => "1").merge(values))
    script.run
  end

  it "does up to 20 chamber days of any date by default" do
    run_with({})
    expect(StateBackfill).to have_received(:new).with(hash_including(limit: 20, dates: nil..nil))
    expect(StateListings).to have_received(:new).with("root", anything, dates: nil..nil, by_hand: false)
  end

  it "does every day in a range" do
    dates = Date.new(2026, 9, 1)..Date.new(2026, 9, 30)
    run_with("STATE_FROM" => "2026-09-01", "STATE_TO" => "2026-09-30", "STATE_BY_HAND" => "1")
    expect(StateBackfill).to have_received(:new).with(hash_including(limit: 0, dates: dates))
    expect(StateListings).to have_received(:new).with("root", anything, dates: dates, by_hand: true)
  end

  it "keeps a limit given with a range" do
    run_with("STATE_FROM" => "2026-09-01", "STATE_BACKFILL_LIMIT" => "3")
    expect(StateBackfill).to have_received(:new).with(hash_including(limit: 3, dates: Date.new(2026, 9, 1)..nil))
  end

  it "refuses a range that ends before it starts" do
    expect { run_with("STATE_FROM" => "2026-09-02", "STATE_TO" => "2026-09-01") }
      .to raise_error(SystemExit).and output(/STATE_FROM must not be after STATE_TO/).to_stderr
  end

  it "says which date it couldn't read" do
    expect { run_with("STATE_FROM" => "soon") }.to raise_error(SystemExit).and output(/STATE_FROM: Not a date: soon/).to_stderr
  end
end
