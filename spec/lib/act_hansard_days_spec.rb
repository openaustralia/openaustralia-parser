# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "act_hansard_days"

RSpec.describe ActHansardDays do
  subject(:days) { described_class.new(output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { page }) }

  let(:output_dir) { Dir.mktmpdir }
  let(:speakers) { instance_double(ActSpeakers) }
  let(:date) { Date.new(2025, 5, 6) }
  let(:page) do
    <<~XML
      <?xml version="1.0"?><pdf2xml><page number="5">
      <fontspec id="0" size="18" family="TimesNewRomanPSMT"/><fontspec id="1" size="21" family="Arial"/>
      <text top="100" left="135" font="1"><b>Tuesday, 6 May 2025</b></text>
      <text top="120" left="135" font="1"><b>Petitions</b></text>
      <text top="140" left="135" font="0"><b>MR SPEAKER</b></text><text top="140" left="250" font="0"> (Mr Parton) (10.00): Members.</text>
      <text top="160" left="135" font="0"> </text>
      <text top="180" left="135" font="0"><b>MS SAMPLE</b></text><text top="180" left="250" font="0"> (Kurrajong) (10.02): I thank the member.</text>
      <text top="200" left="135" font="0">The Assembly voted—</text>
      <text top="220" left="300" font="0">Ayes 1</text><text top="220" left="600" font="0">Noes 1</text>
      <text top="240" left="185" width="100" font="0">Ada Example</text><text top="240" left="535" width="100" font="0">Cy Placeholder</text>
      </page></pdf2xml>
    XML
  end

  def proof = ActHansardDays::Day.new(date: date, draft: true, pdf: "P250506.pdf", url: "https://example.org/PDF/P250506.pdf", index: "https://example.org/2025.htm")
  def final = ActHansardDays::Day.new(date: date, draft: false, pdf: "20250506.pdf", url: "https://example.org/PDF/20250506.pdf", index: "https://example.org/2025.htm")

  before do
    allow(speakers).to receive(:find).and_return(nil)
    allow(speakers).to receive(:find).with("MR SPEAKER", date, role: "(Mr Parton)", chair: "Mr Parton").and_return(18)
    allow(speakers).to receive(:find).with("MS SAMPLE", date, role: "(Kurrajong)", chair: nil).and_return(3)
    allow(speakers).to receive(:find).with("Ada Example", date).and_return(1)
  end

  after { FileUtils.remove_entry(output_dir) }

  def folder = File.join(output_dir, described_class::HOUSE_FOLDER, "2025-05-06")
  def xml = Nokogiri::XML(File.read(File.join(folder, "day.xml")))
  def event = JSON.parse(File.read(File.join(folder, "event.json")))

  describe "#write" do
    let!(:unmatched) { days.write(proof) }

    it "gives the Speaker the act id of the member in the Chair" do
      expect(xml.at_xpath("//speech[@name='MR SPEAKER']")["actid"]).to eq("18")
    end

    it "gives a speaker their act id" do
      expect(xml.at_xpath("//speech[@name='MS SAMPLE']")["actid"]).to eq("3")
    end

    it "keeps the words before a division with their speaker" do
      expect(xml.at_xpath("//speech[@actid='3']").text.strip).to eq("I thank the member.")
    end

    it "keeps the proof if the converted XML ends partway through the sitting" do
      partial = page.split("The Assembly voted").first
      broken = described_class.new(output_dir: output_dir, speakers: speakers, pdftohtml: ->(_pdf) { partial })
      expect { broken.write(final) }.to raise_error(ActHansardParser::Error, /XML/)
      expect(event["draft"]).to be(true)
      expect(xml.at_xpath("//ayes/member")["actid"]).to eq("1")
    end

    it "restores the proof if installing the final fails" do
      allow(File).to receive(:rename).and_call_original
      allow(File).to receive(:rename).with("#{folder}.tmp", folder).and_raise(Errno::EIO)
      expect { days.write(final) }.to raise_error(Errno::EIO)
      expect(event["draft"]).to be(true)
      expect(xml.root["draft"]).to eq("true")
    end

    it "gives a division member their act id" do
      expect(xml.at_xpath("//ayes/member")["actid"]).to eq("1")
    end

    it "lists the names it couldn't match" do
      expect(unmatched).to eq("Cy Placeholder" => 1)
    end

    it "marks a proof as a draft" do
      expect(xml.root["draft"]).to eq("true")
    end

    it "records where the day came from and its licence" do
      expect(event).to eq("date" => "2025-05-06", "draft" => true, "pdf" => "https://example.org/PDF/P250506.pdf",
                          "index" => "https://example.org/2025.htm", "licence" => "CC BY-NC-ND 4.0", "rights" => "ACT Legislative Assembly")
    end

    it "rejects a PDF for another day before replacing the saved day" do
      expect { days.write(final.dup.tap { |day| day.date += 1 }) }.to raise_error(ActHansardParser::Error, /date/)
    end

    context "when the final replaces the proof" do
      before do
        File.write(File.join(folder, "stale.txt"), "left from before")
        days.write(final)
      end

      it "restores an interrupted final before rejecting a proof" do
        File.rename(folder, "#{folder}.old")
        expect { days.write(proof) }.to raise_error(described_class::Error, /published day/)
        expect(event["draft"]).to be(false)
      end

      it "writes the final" do
        expect(event).to include("draft" => false, "pdf" => "https://example.org/PDF/20250506.pdf")
      end

      it "rewrites the folder whole" do
        expect(Dir.children(folder).sort).to eq(%w[day.xml event.json])
      end
    end
  end
end
