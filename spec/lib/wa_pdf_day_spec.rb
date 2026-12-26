# frozen_string_literal: true

require "spec_helper"
require "wa_pdf_day"

RSpec.describe WaPdfDay do
  subject(:day) { described_class.new(Date.new(1981, 9, 22), "lh") }

  let(:page) { "LEGISLATIVE ASSEMBLY\nTuesday, 22 September 1981\n\nMR J. SAMPLE (Example) [2.30 pm]: Roads & bridges.\n\nQuestion put." }

  it "keeps the original words, including procedural text, with the speaker and page" do
    doc = Nokogiri::XML(day.convert(page))
    expect(doc.at_xpath("//header/date/@date").text).to eq("1981-09-22")
    expect(doc.at_xpath("//subject/name").text).to eq("PDF page 1")
    expect(doc.at_xpath("//talker/name").text).to eq("MR J. SAMPLE")
    expect(doc.at_xpath("//talker/text").text).to include("Roads & bridges.")
    expect(doc.at_xpath("//subject/text[last()]").text).to eq("Question put.")
  end

  it "accepts a page terminator but rejects one or more final scans" do
    expect(day.convert("#{page}\f")).to include("PDF page 1")
    ["#{page}\f\f", "#{page}\f\f\f"].each do |text|
      expect { day.convert(text) }.to raise_error(WaPdfDay::Error, /unreadable/)
    end
  end

  it "checks every empty page, including multiple trailing pages" do
    allow(Open3).to receive(:capture3).with("pdftotext", any_args).and_return(["#{page}\f\f\f", "", double(success?: true)])
    white = ["P5\n2 1\n255\n\xFF\xFF".b, "", double(success?: true)]
    allow(Open3).to receive(:capture3).with("pdftoppm", "-gray", "-singlefile", "-f", "2", any_args).and_return(white)
    allow(Open3).to receive(:capture3).with("pdftoppm", "-gray", "-singlefile", "-f", "3", any_args)
                                      .and_return(white, ["P5\n2 1\n255\n\xFF".b, "", double(success?: true)])
    expect(day.extract("%PDF-")).to include("PDF page 1")
    expect { day.extract("%PDF-") }.to raise_error(WaPdfDay::Error, /unreadable/)
  end

  it "rejects a PDF whose last page needs OCR" do
    allow(Open3).to receive(:capture3).with("pdftotext", any_args).and_return(["#{page}\f\f", "", double(success?: true)])
    allow(Open3).to receive(:capture3).with("pdftoppm", any_args).and_return(["P5\n2 1\n255\n\xFF\x00".b, "", double(success?: true)])
    expect { day.extract("%PDF-") }.to raise_error(WaPdfDay::Error, /unreadable/)
  end

  it "preserves page numbers after a blank cover verso but rejects scans" do
    text = "Parliamentary Debates\n#{page}\f\f#{page}"
    success = double(success?: true)
    allow(Open3).to receive(:capture3).with("pdftotext", any_args).and_return([text, "", success])
    allow(Open3).to receive(:capture3).with("pdftoppm", any_args)
                                      .and_return(["P5\n1 1\n255\n\xFF".b, "", success], ["P5\n1 1\n255\n\x00".b, "", success])
    expect(day.extract("%PDF-")).to include("PDF page 3")
    expect { day.extract("%PDF-") }.to raise_error(WaPdfDay::Error, /unreadable/)
  end

  it "rejects a challenge page, proof, wrong house, wrong date or unreadable scan" do
    expect { day.extract("<html>challenge</html>") }.to raise_error(WaPdfDay::Error)
    ["PROOF\n#{page}", page.sub("ASSEMBLY", "COUNCIL"), page.sub("1981", "1980"), "#{page}\f 2 \f", ""].each do |bad|
      expect { day.convert(bad) }.to raise_error(WaPdfDay::Error)
    end
  end
end
