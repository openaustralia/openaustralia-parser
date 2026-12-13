# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../vic-photos"
require "tmpdir"

RSpec.describe VicPhotos do
  let(:image) { File.binread(File.expand_path("../fixtures/images/JohnCurtin-150w.jpg", __dir__)) }
  let(:data_dir) { Dir.mktmpdir }
  let(:output_dir) { Dir.mktmpdir }
  let(:fetcher) do
    instance_double(VicMembersFetcher, photos: { 1 => "/a/member-photo/1.jpg", 2 => "/b/member-photo/2.jpg",
                                                 3 => "/c/member-photo/3.jpg", 99 => "/d/member-photo/99.jpg" })
  end

  def run
    described_class.new(output: output_dir, fetcher: fetcher, data_dir: data_dir).run
  end

  def size_of(size, person_id)
    Magick::Image.ping(File.join(output_dir, size, "#{person_id}.jpg")).first.then { |i| [i.columns, i.rows] }
  end

  before do
    FileUtils.mkdir_p(File.join(data_dir, "vic"))
    File.write(File.join(data_dir, "vic", "people.csv"),
               "vic id,title,first name,last name\n1,Ms,Pat,Placeholder\n2,Mr,Sam,Sample\n3,Dr,Alex,Example\n")
    File.write(File.join(data_dir, "person-links.csv"),
               "person id,state,state id,name\n19998,VIC,2,Sam Sample\n19999,VIC,3,Alex Example\n")
    FileUtils.mkdir_p(File.join(output_dir, "mps"))
    File.write(File.join(output_dir, "mps", "19999.jpg"), "federal")
    allow(fetcher).to receive(:photo).and_return(image)
  end

  after { [data_dir, output_dir].each { |dir| FileUtils.remove_entry(dir) } }

  it "names a photo by the person id the member number gives" do
    expect { run }.to output.to_stdout
    expect(File).to exist(File.join(output_dir, "mpsXL", "4000001.jpg"))
  end

  it "makes each size the federal photos come in" do
    expect { run }.to output.to_stdout
    expect(%w[mps mpsL mpsXL].map { |size| size_of(size, 4_000_001) }).to eq([[44, 59], [88, 118], [150, 200]])
  end

  it "gives a linked person with no photo their Victorian one" do
    expect { run }.to output.to_stdout
    expect(File).to exist(File.join(output_dir, "mps", "19998.jpg"))
  end

  it "keeps a linked person's federal photo" do
    expect { run }.to output.to_stdout
    expect(File.read(File.join(output_dir, "mps", "19999.jpg"))).to eq("federal")
  end

  it "doesn't fetch a photo already in every size" do
    expect { run }.to output.to_stdout
    expect { run }.to output(/Wrote 0 photos/).to_stdout
  end

  it "logs what it did with each member" do
    expect { run }.to output(/4000001 Pat Placeholder: wrote.*19999 Alex Example: kept the federal photo/m).to_stdout
  end

  it "skips anyone not in data/vic" do
    expect { run }.to output(/skipped 1 people not in data/).to_stdout
  end
end
