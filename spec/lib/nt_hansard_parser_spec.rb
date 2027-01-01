# frozen_string_literal: true

require "spec_helper"
require "nt_hansard_parser"

RSpec.describe NtHansardParser do
  subject(:items) { described_class.new(xml).items }

  # A page of pdftohtml -xml output. Each line is [left, text], with text in <b> when it is bold, and lines run down
  # the page 20 apart.
  def page(*lines, number: 2)
    texts = lines.each_with_index.flat_map do |line, n|
      # A line is [left, text], or a list of those for several pieces of text on one line.
      (line.first.is_a?(Array) ? line : [line]).map do |left, text|
        %(<text top="#{100 + (n * 20)}" left="#{left}" width="300" height="19" font="6">#{text}</text>)
      end
    end
    %(<page number="#{number}" position="absolute" top="0" left="0" height="1262" width="892">#{texts.join}</page>)
  end

  def document(*pages) = %(<?xml version="1.0"?><pdf2xml>#{pages.join}</pdf2xml>)

  let(:opening) { [108, "Madam Speaker Example took the Chair at 10 am."] }
  let(:xml) { document(page(opening, *lines)) }
  let(:lines) { [] }

  def of_type(type) = items.select { |item| item[:type] == type }

  describe "a division" do
    # The names are Mr EXAMPLE and Ms SAMPLE for, and Mrs PLACEHOLDER against, unless given.
    def division(totals, *names)
      names = [[[129, "Mr EXAMPLE"], [270, "Mrs PLACEHOLDER"]], [129, "Ms SAMPLE"]] if names.empty?
      day = document(page(opening, [108, "The Assembly divided:"], [108, " "], totals, *names, [108, "Motion agreed to."]))
      described_class.new(day).items.drop(1)
    end

    let(:votes) { { ayes: ["Mr EXAMPLE", "Ms SAMPLE"], noes: ["Mrs PLACEHOLDER"] } }

    it "lists the ayes and noes" do
      expect(division([[129, "Ayes 2"], [270, "Noes 1"]]).first).to include(votes)
    end

    it "keeps the result out of the names" do
      expect(division([[129, "Ayes 2"], [270, "Noes 1"]]).last).to eq(type: :procedural, paragraphs: ["Motion agreed to."])
    end

    it "reads ayes at the left margin" do
      items = division([[108, "Ayes 2"], [216, "Noes 1"]], [[108, "Mr EXAMPLE"], [216, "Mrs PLACEHOLDER"]], [108, "Ms SAMPLE"])
      expect(items.first).to include(votes)
    end

    it "reads names a little to the left of the totals" do
      items = division([[140, "Ayes 2"], [278, "Noes 1"]], [[126, "Mr EXAMPLE"], [265, "Mrs PLACEHOLDER"]], [126, "Ms SAMPLE"])
      expect(items.first).to include(votes)
    end

    it "splits an aye and a no in one piece of text" do
      items = division([[129, "Ayes 2"], [270, "Noes 1"]], [129, "Mr EXAMPLE  Mrs PLACEHOLDER"], [129, "Ms SAMPLE"])
      expect(items.first).to include(votes)
    end

    it "stops at the result when a total is higher than the names listed" do
      expect(division([[129, "Ayes 2"], [270, "Noes 3"]]).first).to include(**votes, totals: { ayes: 2, noes: 3 })
    end

    it "keeps names past a total that is too low" do
      expect(division([[129, "Ayes 1"], [270, "Noes 1"]]).first).to include(**votes, totals: { ayes: 1, noes: 1 })
    end

    it "raises an error when both totals are one piece of text" do
      expect { division([129, "Ayes 2  Noes 1"]) }.to raise_error(described_class::Error, /one piece of text/)
    end

    it "raises an error without totals" do
      expect { division([129, "Mr EXAMPLE"]) }.to raise_error(described_class::Error, /No totals/)
    end
  end

  describe "#chair" do
    it "is the Speaker who took the Chair" do
      expect(described_class.new(xml).chair).to eq("Example")
    end
  end

  describe "#items" do
    context "with a centred heading in capitals and one in mixed case" do
      let(:lines) { [[400, "<b>PETITION</b>"], [300, "<b>Petition No 1 – Fictional Road</b>"]] }

      it "makes a major heading then a minor one" do
        expect(items.drop(1).map { |i| [i[:type], i[:text]] }).to eq([[:major, "PETITION"], [:minor, "Petition No 1 – Fictional Road"]])
      end
    end

    context "with a heading that wraps onto a second line" do
      let(:lines) { [[200, "<b>SAMPLE LEGISLATION AMENDMENT</b>"], [400, "<b>BILL</b>"]] }

      it "joins the two lines" do
        expect(of_type(:major).map { |i| i[:text] }).to eq(["SAMPLE LEGISLATION AMENDMENT BILL"])
      end
    end

    context "with a long heading starting near the margin" do
      let(:lines) { [[122, "<b>Petition No 2 – A Very Long Fictional Petition Title</b>"], [108, "<b>Mr EXAMPLE (Northpoint):</b>"]] }

      it "keeps it a heading" do
        expect(of_type(:minor).map { |i| i[:text] }).to eq(["Petition No 2 – A Very Long Fictional Petition Title"])
      end
    end

    context "with a heading flush left" do
      let(:lines) { [[108, "<b>Consideration in detail</b>"], [108, "<b>Mr EXAMPLE (Northpoint):</b>"]] }

      it "does not read it into the next label" do
        expect(of_type(:speech).first[:name]).to eq("Mr EXAMPLE")
      end
    end

    context "with a speaker's label" do
      let(:lines) { [[108, "<b>Ms SAMPLE (Southpoint):</b>"], [108, "I thank the member."]] }

      it "names the speaker" do
        expect(of_type(:speech).first).to include(kind: "speech", name: "Ms SAMPLE", role: "(Southpoint)")
      end

      it "keeps what they said" do
        expect(of_type(:speech).first[:paragraphs]).to eq(["I thank the member."])
      end
    end

    context "with a label wrapping onto a second line" do
      let(:lines) { [[108, "<b>Mrs EXAMPLE (Chair of the Sample</b>"], [108, "<b>Committee):</b>"]] }

      it "reads the whole label" do
        expect(of_type(:speech).first[:role]).to eq("(Chair of the Sample Committee)")
      end
    end

    context "with a member printed with an initial" do
      let(:lines) { [[108, "<b>J SAMPLE:</b>"]] }

      it "keeps the initial" do
        expect(of_type(:speech).first[:name]).to eq("J SAMPLE")
      end
    end

    context "with an interjection in mixed case" do
      let(:lines) { [[108, "<b>Mr O’Example:</b>"]] }

      it "reads it as an interjection" do
        expect(of_type(:speech).first).to include(kind: "interjection", name: "Mr O’EXAMPLE")
      end
    end

    context "with a capitalised name after an apostrophe" do
      let(:lines) { [[108, "<b>Mr O’EXAMPLE:</b>"]] }

      it "reads it as a speech" do
        expect(of_type(:speech).first[:kind]).to eq("speech")
      end
    end

    context "with a question and its answer" do
      let(:lines) do
        [[108, "<b>Ms SAMPLE to MINISTER for ROADS and</b>"], [108, "<b>FICTIONAL PLACES</b>"], [108, "Will the minister act?"],
         [108, " "], [108, "<b>ANSWER</b>"], [108, "Yes."]]
      end

      it "names who asked" do
        expect(of_type(:speech).first).to include(kind: "question", name: "Ms SAMPLE")
      end

      it "joins a portfolio that wraps" do
        expect(of_type(:speech).first[:to]).to eq("MINISTER for ROADS and FICTIONAL PLACES")
      end

      it "gives the answer that portfolio" do
        expect(of_type(:speech).last).to include(kind: "answer", portfolio: "MINISTER for ROADS and FICTIONAL PLACES")
      end
    end

    context "with a question to the Treasurer" do
      let(:lines) { [[108, "<b>Mr EXAMPLE to the TREASURER</b>"]] }

      it "reads it as a question" do
        expect(of_type(:speech).first[:to]).to eq("TREASURER")
      end
    end

    context "with a word broken at a hyphen" do
      let(:lines) { [[108, "<b>Ms SAMPLE:</b>"], [108, "This is a back-to-"], [108, "school program."]] }

      it "joins it without a space" do
        expect(of_type(:speech).first[:paragraphs]).to eq(["This is a back-to-school program."])
      end
    end

    context "with a draft that never says who took the Chair" do
      let(:xml) { document(page([108, "Draft Daily Hansard"], number: 1), page([400, "<b>VISITORS</b>"])) }

      it "starts at the first heading" do
        expect(items.first).to eq(type: :major, text: "VISITORS")
      end
    end

    context "with no business at all" do
      let(:xml) { document(page([108, "Draft Daily Hansard"], number: 1)) }

      it "raises an error" do
        expect { items }.to raise_error(described_class::Error)
      end
    end
  end
end
