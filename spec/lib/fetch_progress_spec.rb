# frozen_string_literal: true

require "spec_helper"
require "io/console"
require "stringio"
require "fetch_progress"

RSpec.describe FetchProgress do
  subject(:progress) { described_class.new(state: "New South Wales", output: output, clock: -> { now[0] }) }

  let(:output) { StringIO.new }
  let(:now) { [100.0] }

  def run
    progress.plan("2011" => 2, "2012" => 0, "2013" => 1)
    progress.write("a log line\n")
    progress.doing("fetching 2011-03-01 Legislative Assembly")
    progress.request("https://example.org/a") { now[0] += 1.5 }
    progress.step("2011")
    progress.finish
  end

  context "when the output is not a terminal" do
    before { run }

    it "writes the log lines as they are" do
      expect(output.string).to eq("a log line\n")
    end
  end

  context "when the output is a terminal" do
    before do
      def output.tty? = true
      def output.winsize = [24, 200]
      run
    end

    it "writes the log lines" do
      expect(output.string).to include("a log line\n")
    end

    it "draws a bar for each year with days to fetch" do
      expect(output.string).to include("2011 |").and include("2013 |")
    end

    it "draws no bar for a year with none" do
      expect(output.string).not_to include("2012 |")
    end

    it "fills in the year being fetched" do
      expect(output.string).to include("#{'=' * 20}#{' ' * 20}| 1/2")
    end

    it "says what is being fetched under the bars" do
      expect(output.string).to include("| 0/1\nNew South Wales: fetching 2011-03-01 Legislative Assembly\n")
    end

    it "shows the request being waited on" do
      expect(output.string).to include("Waiting 0.0s on https://example.org/a")
    end

    it "keeps the request line once the answer is in, so the bars don't jump" do
      expect(output.string).to include("Got https://example.org/a in 1.5s")
    end

    it "shows how long responses took" do
      expect(output.string).to include("Responses: last 1.5s, average 1.5s and slowest 1.5s over the last 1")
    end

    it "takes the status line away at the end" do
      expect(output.string).to end_with("| 0/1\n")
    end

    it "clears the bars before each log line" do
      expect(output.string).to include("\e[2F\e[J")
    end
  end

  context "when part of a day is fetched" do
    before do
      def output.tty? = true
      def output.winsize = [24, 200]
      progress.plan("2011" => 2)
      progress.year("2011")
      now[0] += 60
      progress.doing("fetching 2011-03-01 Legislative Assembly: topic 3 of 4", part: 0.5)
    end

    it "fills in part of the year's bar" do
      expect(output.string).to include("2011 |#{'=' * 10}#{' ' * 30}| 0/2  fetching")
    end

    it "says roughly how long the year has left" do
      expect(output.string).to include("fetching, about 3m left")
    end

    it "says roughly how long the whole run has left" do
      expect(output.string).to include("About 3m left for all 2 chamber days")
    end
  end

  context "when lines are wider than the terminal" do
    before do
      def output.tty? = true
      def output.winsize = [24, 20]
      progress.doing("x" * 30)
      progress.write("a log line\n")
    end

    it "moves up over every row they wrapped onto" do
      expect(output.string).to include("\e[3F\e[J")
    end
  end
end
