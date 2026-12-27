# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "nt_hansard_days"

RSpec.describe NtHansardDays do
  subject(:days) { described_class.new(pdf_dir: pdf_dir, output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { page }) }

  let(:pdf_dir) { Dir.mktmpdir }
  let(:output_dir) { Dir.mktmpdir }
  let(:speakers) { instance_double(NtSpeakers) }
  let(:page) do
    <<~XML
      <?xml version="1.0"?><pdf2xml><page number="2">
      <text top="80" left="400"><b>MOTION</b></text>
      <text top="100" left="108"><b>Ms SAMPLE (Southpoint):</b></text><text top="100" left="300">I thank the member.</text>
      <text top="120" left="108">The Assembly divided:</text>
      <text top="130" left="129">Ayes 1</text><text top="130" left="270">Noes 1</text>
      <text top="140" left="129">Mr EXAMPLE</text><text top="140" left="270">Ms PLACEHOLDER</text>
      <text top="160" left="108"> </text>
      <text top="180" left="108">Motion agreed to; Bill read a third time.</text>
      </page></pdf2xml>
    XML
  end

  def metadata = { "Copyright owner" => ["Sample Assembly"], "License" => ["https://example.org/licence"] }

  # A fictional record, as fetch-nt-pdfs.rb saves it beside its PDF.
  def record(id, title)
    File.write(File.join(pdf_dir, "#{id}.json"), JSON.generate(
                                                   "title" => title, "start_date" => "2025-05-13T00:00:00.000Z", "handle" => "https://hdl.handle.net/10070/#{id}",
                                                   "pdfpath" => "ts/1/#{id}/sample day.pdf",
                                                   "metadata" => JSON.generate(metadata)
                                                 ))
    File.write(File.join(pdf_dir, "#{id}.pdf"), "%PDF-")
  end

  before do
    allow(speakers).to receive(:find).and_return(nil)
    allow(speakers).to receive(:find).with("Ms SAMPLE", Date.new(2025, 5, 13), role: "(Southpoint)", chair: nil).and_return(2)
    allow(speakers).to receive(:find).with("Mr EXAMPLE", Date.new(2025, 5, 13), chair: nil).and_return(1)
  end

  after { [pdf_dir, output_dir].each { |dir| FileUtils.remove_entry(dir) } }

  describe "#days" do
    before do
      record(1, "Draft Daily Hansard - Day 1 - 13 May 2025")
      record(2, "Debates and Questions - Day 1 - 13 May 2025")
      record(3, "Minutes of Proceedings for Meeting 1 on Tuesday 13 May 2025")
    end

    it "leaves out records that aren't Hansard" do
      expect(days.days.size).to eq(1)
    end

    it "prefers the final record to the draft" do
      expect(days.days.first.record["handle"]).to end_with("/2")
    end
  end

  describe "#write" do
    before { record(2, "Debates and Questions - Day 1 - 13 May 2025") }

    let!(:unmatched) { days.write(days.days.first) }

    def written(file) = File.read(File.join(output_dir, described_class::HOUSE_FOLDER, "2025-05-13", file))
    def xml = Nokogiri::XML(written("day.xml"))
    def event = JSON.parse(written("event.json"))

    it "gives a speaker their nt id" do
      expect(xml.at_xpath("//speech")["ntid"]).to eq("2")
    end

    it "gives a division member their nt id" do
      expect(xml.at_xpath("//ayes/member")["ntid"]).to eq("1")
    end

    it "gives a division its id, number and result" do
      expect(xml.at_xpath("//division").to_h).to eq("id" => "au.org.openaustralia.nt.assembly.division.2025-05-13.1", "number" => "1",
                                                    "result" => "Motion agreed to; Bill read a third time.")
    end

    it "warns when parsing the day again changes a division" do
      changed = page.sub("Motion agreed to; Bill read a third time.", "Motion not agreed to.")
      writer = described_class.new(pdf_dir: pdf_dir, output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { changed })
      expect { writer.write(writer.days.first) }.to output(/division.2025-05-13.1 has different result/).to_stderr
    end

    it "lists the names it couldn't match" do
      expect(unmatched).to eq("Ms PLACEHOLDER" => 1)
    end

    it "warns when a division's total doesn't match its names" do
      misprint = page.sub("Noes 1", "Noes 2")
      writer = described_class.new(pdf_dir: pdf_dir, output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { misprint })
      expect { writer.write(writer.days.first) }.to output(/2025-05-13: a division lists 1 ayes and 1 noes/).to_stderr
    end

    it "links the PDF" do
      expect(event["pdf"]).to eq("#{described_class::STORAGE}ts/1/2/sample%20day.pdf")
    end

    it "keeps the licence" do
      expect(event["licence"]).to eq(["https://example.org/licence"])
    end

    context "when the details can't be built" do
      before do
        broken = days.days.first.dup.tap { |day| day.record = day.record.except("pdfpath") }
        heading = '<?xml version="1.0"?><pdf2xml><page number="2"><text top="80" left="400"><b>MOTION</b></text></page></pdf2xml>'
        described_class.new(pdf_dir: pdf_dir, output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { heading }).write(broken)
      rescue KeyError
        nil
      end

      it "keeps the saved transcript" do
        expect(xml.at_xpath("//speech")).not_to be_nil
      end
    end

    context "with a final day saved" do
      def draft = described_class::Day.new(date: Date.new(2025, 5, 13), draft: true, record: {}, pdf: "draft.pdf")

      it "doesn't write a draft over it" do
        expect(days.write(draft)).to be_nil
      end

      it "keeps the final day" do
        days.write(draft)
        expect(event["draft"]).to be(false)
      end
    end

    context "with only Use naming CC BY" do
      def metadata = { "Copyright owner" => ["Sample Assembly"], "Use" => [described_class::CC_BY_USE] }

      it "links CC BY" do
        expect(event["licence"]).to eq([described_class::CC_BY])
      end
    end
  end
end
