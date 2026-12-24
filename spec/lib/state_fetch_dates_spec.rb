# frozen_string_literal: true

require "spec_helper"
require "state_fetch_dates"

RSpec.describe StateFetchDates do
  let(:today) { Date.new(2026, 12, 21) }

  def range(args, all: false)
    described_class.range(args, all: all, today: today)
  end

  it "covers the current month so far with no dates" do
    expect(range([])).to eq([Date.new(2026, 12, 1), today])
  end

  it "covers every day since 2010 with --all" do
    expect(range([], all: true)).to eq([Date.new(2010, 1, 1), today])
  end

  it "covers one day given one date" do
    expect(range(["2026-11-03"])).to eq([Date.new(2026, 11, 3), Date.new(2026, 11, 3)])
  end

  it "covers the days between two dates" do
    expect(range(%w[2026-11-01 today])).to eq([Date.new(2026, 11, 1), today])
  end

  it "reads yesterday" do
    expect(range(["yesterday"])).to eq([Date.new(2026, 12, 20), Date.new(2026, 12, 20)])
  end

  it "refuses --all with dates" do
    expect { range(["2026-11-01"], all: true) }.to raise_error(ArgumentError, /not both/)
  end

  it "refuses more than two dates" do
    expect { range(%w[2026-11-01 2026-11-02 2026-11-03]) }.to raise_error(ArgumentError)
  end

  it "refuses something that is not a date" do
    expect { range(["soon"]) }.to raise_error(ArgumentError, "Not a date: soon")
  end
end
