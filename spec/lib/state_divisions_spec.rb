# frozen_string_literal: true

require "spec_helper"
require "state_divisions"

RSpec.describe StateDivisions do
  def day(ayes: ["Mr EXAMPLE"], result: "Motion agreed to.", id: "one")
    members = ayes.map { |name| "<member>#{name}</member>" }.join
    Nokogiri::XML(%(<day><division id="#{id}" result="#{result}"><ayes>#{members}</ayes><noes><member>Ms SAMPLE</member></noes></division></day>))
  end

  describe "#next_attributes" do
    it "numbers the day's divisions from 1" do
      divisions = described_class.new("nt.assembly", Date.new(2025, 5, 13))
      expect([divisions.next_attributes, divisions.next_attributes])
        .to eq([{ id: "au.org.openaustralia.nt.assembly.division.2025-05-13.1", number: 1 },
                { id: "au.org.openaustralia.nt.assembly.division.2025-05-13.2", number: 2 }])
    end
  end

  describe ".repeats" do
    it "is empty when everyone votes once" do
      expect(described_class.repeats(day)).to eq([])
    end

    it "names someone listed twice on one side" do
      expect(described_class.repeats(day(ayes: ["Mr EXAMPLE", "Mr EXAMPLE"]))).to eq(["one lists Mr EXAMPLE more than once"])
    end

    it "names someone listed on both sides" do
      expect(described_class.repeats(day(ayes: ["Ms SAMPLE"]))).to eq(["one lists Ms SAMPLE more than once"])
    end
  end

  describe ".changes" do
    it "is empty when nothing changed" do
      expect(described_class.changes(day, day)).to eq([])
    end

    it "ignores the order of the names" do
      expect(described_class.changes(day(ayes: %w[A B]), day(ayes: %w[B A]))).to eq([])
    end

    it "reports different votes and a different result" do
      expect(described_class.changes(day, day(ayes: ["Mrs PLACEHOLDER"], result: "Motion not agreed to.")))
        .to eq(["one has different votes and result"])
    end

    it "reports a division that is gone" do
      expect(described_class.changes(day, day(id: "two"))).to eq(["one is gone"])
    end
  end
end
