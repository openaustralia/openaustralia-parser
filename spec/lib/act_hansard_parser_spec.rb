# frozen_string_literal: true

require "spec_helper"
require "act_hansard_parser"

RSpec.describe ActHansardParser do
  subject(:items) { described_class.new(xml).items }

  # A page of pdftohtml -xml output. Each line is [left, text] in Times, or [left, text, font] with font "21" or "18"
  # for Arial of that size; text is in <b> when it is bold and <i> when italic, and each run of it is a piece of text
  # of its own, as pdftohtml makes it. Lines run down the page 20 apart, and letters are 11 wide.
  def page(*lines, number: 5)
    texts = lines.each_with_index.flat_map do |(left, text, font), n|
      text.split(%r{(<[bi]>.*?</[bi]>)}).reject(&:empty?).map do |run|
        width = run.gsub(/<[^>]+>/, "").length * 11
        %(<text top="#{100 + (n * 20)}" left="#{left}" width="#{width}" height="24" font="#{font || 'times'}">#{run}</text>).tap { left += width }
      end
    end
    %(<page number="#{number}" position="absolute" top="0" left="0" height="1263" width="892">#{texts.join}</page>)
  end

  def document(*pages)
    fonts = %(<fontspec id="times" size="18" family="TimesNewRomanPSMT"/><fontspec id="21" size="21" family="Arial"/>
              <fontspec id="18" size="18" family="Arial"/>)
    %(<?xml version="1.0"?><pdf2xml>#{fonts}#{pages.join}</pdf2xml>)
  end

  let(:opening) { [135, "<b>Tuesday, 6 May 2025</b>", "21"] }
  let(:xml) { document(page(opening, *lines)) }
  let(:lines) { [] }

  def of_type(type) = items.select { |item| item[:type] == type }

  context "with a day's first pages, as pdftohtml makes them" do
    let(:xml) { File.read(File.expand_path("../fixtures/act/tP261203-excerpt.xml", __dir__)) }

    it "starts at the day's first label, after the cover and contents" do
      expect(items.first).to include(type: :speech, name: "MR SPEAKER", role: "(Mr Hanson)", time: "10.00")
    end

    it "leaves out the running headers and footers" do
      text = items.flat_map { |item| item[:paragraphs] || [item[:text]] }.join(" ")
      expect(text).not_to match(/Legislative Assembly for the ACT|PROOF|P4326|3 December 2026 /)
    end

    it "reads a label whose office wraps onto a third line" do
      expect(of_type(:speech).last).to include(name: "DR PATERSON", time: "5.52",
                                               role: "(Murrumbidgee—Minister for Health, Minister for Mental Health, Minister for Police, " \
                                                     "Fire and Emergency Services, and Minister for Gaming Reform)")
    end

    it "lists a division's ayes and noes" do
      expect(of_type(:division).first).to eq(
        type: :division, ayes: ["Chiaka Barry", "Jeremy Hanson", "James Milligan", "Deborah Morris", "Mark Parton"],
        noes: ["Yvette Berry", "Andrew Braddock", "Fiona Carrick", "Leanne Castley", "Tara Cheyne", "Jo Clay", "Thomas Emerson",
               "Laura Nuttall", "Suzanne Orr", "Marisa Paterson", "Chris Steel", "Rachel Stephen-Smith", "Caitlin Tough",
               "Rebecca Vassarotti", "Taimus Werner-Gibbings"]
      )
    end

    it "records the outcome after a division as procedural" do
      expect(items[items.index { |item| item[:type] == :division } + 1]).to eq(type: :procedural, paragraphs: ["Question resolved in the negative."])
    end
  end

  context "with bold Arial headings in two sizes" do
    let(:lines) { [[135, "<b>Petitions</b>", "21"], [135, "<b>Fisher playground—upgrade—petition 32-25</b>", "18"]] }

    it "makes a major heading then a minor one" do
      expect(items.map { |i| [i[:type], i[:text]] }).to eq([[:major, "Petitions"], [:minor, "Fisher playground—upgrade—petition 32-25"]])
    end
  end

  context "with a heading wrapping onto a second line" do
    let(:lines) { [[135, "<b>Integrity Commission and Statutory Office Holders—Standing</b>", "21"], [135, "<b>Committee</b>", "21"]] }

    it "joins the two lines" do
      expect(of_type(:major).map { |i| i[:text] }).to eq(["Integrity Commission and Statutory Office Holders—Standing Committee"])
    end
  end

  context "with a heading broken after a dash" do
    let(:lines) { [[135, "<b>Public schools—senior secondary language courses—</b>", "18"], [135, "<b>standing order 118AA</b>", "18"]] }

    it "joins the two lines without a space" do
      expect(of_type(:minor).map { |i| i[:text] }).to eq(["Public schools—senior secondary language courses—standing order 118AA"])
    end
  end

  context "with headings for several petitions in a row" do
    let(:lines) do
      [[135, "<b>Government—investments and procurement—petitions 55-25 and 69-25</b>", "18"],
       [135, "<b>Ecosystems—understorey planting—petitions 28-25 and 61-25</b>", "18"]]
    end

    it "keeps them apart" do
      expect(of_type(:minor).size).to eq(2)
    end
  end

  context "with the time of meeting in bold Arial" do
    let(:lines) { [[135, "<b>The Assembly met at 10 am.</b>", "18"]] }

    it "makes it procedural, not a heading" do
      expect(items).to eq([{ type: :procedural, paragraphs: ["The Assembly met at 10 am."] }])
    end
  end

  context "with a speaker's label" do
    let(:lines) { [[135, "<b>MS LEE</b> (Kurrajong) (10.02): I thank the member."], [135, "We agree."]] }

    it "names the speaker, their electorate and the time" do
      expect(items.first).to include(kind: "speech", name: "MS LEE", role: "(Kurrajong)", time: "10.02", label: "MS LEE (Kurrajong) (10.02):")
    end

    it "keeps what they said" do
      expect(items.first[:paragraphs]).to eq(["I thank the member. We agree."])
    end
  end

  context "with a label spoken by leave" do
    let(:lines) { [[135, "<b>MRS MORRIS</b> (Brindabella) (11.44), by leave: I table a paper."]] }

    it "starts the speech after the colon" do
      expect(items.first).to include(name: "MRS MORRIS", time: "11.44", paragraphs: ["I table a paper."])
    end
  end

  context "with the Speaker named once in brackets" do
    let(:lines) do
      [[135, "<b>MR SPEAKER</b> (Mr Hanson) (10.00): Members:"], [135, " "], [135, "<b>MR SPEAKER</b>: Order!"], [135, " "],
       [135, "<b>MR ASSISTANT SPEAKER</b>: Order!"]]
    end

    it "gives every Speaker's label that member" do
      expect(of_type(:speech).first(2).map { |i| i[:chair] }).to eq(["Mr Hanson", "Mr Hanson"])
    end

    it "leaves an Assistant Speaker the label doesn't name without one" do
      expect(of_type(:speech).last).not_to have_key(:chair)
    end
  end

  context "with an interjection in mixed case" do
    let(:lines) { [[135, "<b>Mr Parton</b>: Do you think they will?"]] }

    it "reads it as an interjection" do
      expect(items.first).to include(kind: "interjection", name: "Mr Parton", paragraphs: ["Do you think they will?"])
    end
  end

  context "with an answer to a question taken on notice" do
    let(:lines) { [[135, "<b>Ms Orr</b> (in reply to a question by Miss Nuttall on"], [135, "Tuesday, 1 December 2026):"], [135, "The agency is responsible."]] }

    it "reads it as an answer" do
      expect(items.first).to include(kind: "answer", name: "Ms Orr", role: "(in reply to a question by Miss Nuttall on Tuesday, 1 December 2026)")
    end
  end

  context "with what the Clerk records after a speech" do
    let(:lines) do
      [[135, "<b>MS LEE</b> (Kurrajong) (10.02): I move the motion."], [135, " "],
       [135, "From <b>Mr Steel</b>, Minister for Transport, in response to a petition:"], [135, " "],
       [135, "Question resolved in the affirmative."], [135, " "],
       [135, "<b>Ms Cheyne</b>, pursuant to standing order 211, presented the following papers:"], [177, "Annual report 2025."], [135, " "],
       [135, "<i>Mr Hanson interjecting</i>—"], [135, " "], [135, "Ms Barry’s amendment No 2 negatived."]]
    end

    it "keeps it out of the speech" do
      expect(of_type(:speech).first[:paragraphs]).to eq(["I move the motion."])
    end

    it "makes it procedural" do
      expect(of_type(:procedural).flat_map { |i| i[:paragraphs] }).to eq(
        ["From Mr Steel, Minister for Transport, in response to a petition:", "Question resolved in the affirmative.", "Ms Cheyne, pursuant to standing order 211, presented the following papers: Annual report 2025.",
         "Mr Hanson interjecting—", "Ms Barry’s amendment No 2 negatived."]
      )
    end
  end

  context "with lines broken at a hyphen and at a dash" do
    let(:lines) { [[135, "<b>MS LEE</b> (Kurrajong) (10.02): This is a back-to-"], [135, "school program—"], [135, "and more."]] }

    it "joins them without a space" do
      expect(items.first[:paragraphs]).to eq(["This is a back-to-school program—and more."])
    end
  end

  context "with a division whose names run together" do
    let(:lines) do
      [[135, "The Assembly voted—"], [300, "Ayes 3     Noes 1"], [185, "Ada Example     Bea Sample"], [535, "Cy Placeholder"],
       [185, "Dee Example"]]
    end

    it "splits them into their columns, read down each column" do
      expect(of_type(:division).first).to include(ayes: ["Ada Example", "Dee Example", "Bea Sample"], noes: ["Cy Placeholder"])
    end
  end

  context "with a division that doesn't add up" do
    let(:lines) { [[135, "The Assembly voted—"], [300, "Ayes 2     Noes 1"], [185, "Ada Example"], [535, "Cy Placeholder"], [535, "Dee Example"]] }

    it "raises an error" do
      expect { items }.to raise_error(described_class::Error, /doesn't add up/)
    end
  end

  context "with a label that never reaches its colon" do
    let(:lines) { [[135, "<b>MS LEE</b> (Kurrajong—Minister for"]] }

    it "raises an error" do
      expect { items }.to raise_error(described_class::Error, /Unreadable label/)
    end
  end

  context "with a centred Times date and bold punctuation" do
    let(:xml) do
      document(page([341, "<b>Tuesday, 13 February 1990</b>"], [85, "<b>MR SPEAKER</b> (Mr Sample) took the chair at 10 am."],
                    [85, "<b>FIRST READING</b>"], [85, "<b>MR EXAMPLE: </b>I move."]))
    end

    it "separates the chair, heading and speech" do
      expect(items.map { |item| item[:type] }).to eq(%i[procedural major speech])
    end
  end

  context "with no day's date at the margin" do
    let(:xml) { document(page([350, "<b>Tuesday, 6 May 2025</b>", "18"], [135, "Petitions .... 1217"], number: 2)) }

    it "raises an error" do
      expect { items }.to raise_error(described_class::Error, /No start/)
    end
  end
end
