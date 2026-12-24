# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../wa-photos"
require "tmpdir"

RSpec.describe WaPhotos do
  let(:image) { File.binread(File.expand_path("../fixtures/images/JohnCurtin-150w.jpg", __dir__)) }
  let(:data_dir) { Dir.mktmpdir }
  let(:output_dir) { Dir.mktmpdir }
  let(:fetcher) { instance_double(WaMembersFetcher, close: nil) }

  def run
    described_class.new(output: output_dir, fetcher: fetcher, data_dir: data_dir).run
  end

  def size_of(size, person_id)
    Magick::Image.ping(File.join(output_dir, size, "#{person_id}.jpg")).first.then { |i| [i.columns, i.rows] }
  end

  before do
    FileUtils.mkdir_p(File.join(data_dir, "wa"))
    File.write(File.join(data_dir, "wa", "people.csv"),
               "wa id,title,first name,last name\n10,Ms,Pat,Placeholder\n20,Mr,Sam,Sample\n30,Dr,Alex,Example\n" \
               "40,Mr,Cy,Nophoto\n")
    File.write(File.join(data_dir, "person-links.csv"),
               "person id,state,state id,name\n19998,WA,20,Sam Sample\n19999,WA,30,Alex Example\n" \
               "19997,VIC,1,Someone Else\n")
    FileUtils.mkdir_p(File.join(output_dir, "mps"))
    File.write(File.join(output_dir, "mps", "19999.jpg"), "federal")
    allow(fetcher).to receive(:photo).and_return(image)
    allow(fetcher).to receive(:photo).with(40).and_return(nil)
  end

  after { [data_dir, output_dir].each { |dir| FileUtils.remove_entry(dir) } }

  it "names a photo by the person id the wa id gives" do
    expect { run }.to output.to_stdout
    expect(File).to exist(File.join(output_dir, "mpsXL", "8000010.jpg"))
  end

  it "makes each size the federal photos come in" do
    expect { run }.to output.to_stdout
    expect(%w[mps mpsL mpsXL].map { |size| size_of(size, 8_000_010) }).to eq([[44, 59], [88, 118], [150, 200]])
  end

  it "gives a linked person with no photo their Western Australian one" do
    expect { run }.to output.to_stdout
    expect(File).to exist(File.join(output_dir, "mps", "19998.jpg"))
  end

  it "keeps a linked person's federal photo" do
    expect { run }.to output.to_stdout
    expect(File.read(File.join(output_dir, "mps", "19999.jpg"))).to eq("federal")
  end

  it "only follows links for Western Australia" do
    expect { run }.to output.to_stdout
    expect(File).not_to exist(File.join(output_dir, "mps", "19997.jpg"))
  end

  it "doesn't read a photo already in every size" do
    expect { run }.to output.to_stdout
    expect { run }.to output(/Wrote 0 photos/).to_stdout
  end

  it "reads the GIF the register sends for some entries" do
    allow(fetcher).to receive(:photo).with(10).and_return(Magick::Image.from_blob(image).first.to_blob { |info| info.format = "GIF" })
    expect { run }.to output.to_stdout
    expect(size_of("mpsXL", 8_000_010)).to eq([150, 200])
  end

  it "never requests a register photo for an archive-only ID" do
    File.open(File.join(data_dir, "wa/people.csv"), "a") { |file| file.puts "900010,,Chris,Example" }
    expect { run }.to output.to_stdout
    expect(fetcher).not_to have_received(:photo).with(900_010)
  end

  it "closes the browser" do
    expect { run }.to output.to_stdout
    expect(fetcher).to have_received(:close)
  end

  it "counts someone whose page has no photo" do
    expect { run }.to output(/no photo for 1 people/).to_stdout
  end
end
