# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "fetch_progress"

RSpec.describe FetchProgress do
  subject(:progress) { described_class.new(output: output) }

  let(:output) { StringIO.new }

  context "when the output is not a terminal" do
    before do
      progress.start("2011", 2)
      progress.write("a log line\n")
      progress.step
      progress.finish
    end

    it "writes the log lines as they are" do
      expect(output.string).to eq("a log line\n")
    end
  end

  context "when the output is a terminal" do
    before do
      def output.tty? = true
      progress.start("2011", 2)
      progress.write("a log line\n")
      progress.step
      progress.step
      progress.finish
    end

    it "writes the log lines" do
      expect(output.string).to include("a log line")
    end

    it "draws the bar to the end" do
      expect(output.string).to include("2011 |").and include("2/2")
    end
  end
end
