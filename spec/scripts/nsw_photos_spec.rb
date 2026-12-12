# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../nsw-photos"
require "tmpdir"

RSpec.describe NswPhotos do
  let(:image) { File.binread(File.expand_path("../fixtures/images/JohnCurtin-150w.jpg", __dir__)) }
  let(:src) { "data:image/jpg;base64,#{Base64.strict_encode64(image)}" }

  it "writes original images using linked and NSW-derived person IDs" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.json")
      output = File.join(dir, "output")
      Dir.mkdir(output)
      File.write(input, JSON.generate([
                                        { id: "2251", name: "Mark Latham", src: src },
                                        { id: "120", name: "Jenny Aitchison", src: src }
                                      ]))

      described_class.new(input, output).run

      expect(File.binread(File.join(output, "10379.jpg"))).to eq(image)
      expect(File.binread(File.join(output, "3000120.jpg"))).to eq(image)
      expect(CSV.read(File.join(output, "manifest.csv"), headers: true).map { |row| row["person_id"] })
        .to eq(%w[10379 3000120])
    end
  end

  it "rejects unknown members before writing photos" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.json")
      File.write(input, JSON.generate([{ id: "999999999", name: "Unknown", src: src }]))

      expect { described_class.new(input, dir).run }.to raise_error(/Unknown NSW member ID/)
      expect(Dir.children(dir)).to eq(["input.json"])
    end
  end

  it "does not overwrite existing photos" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.json")
      photo = File.join(dir, "10379.jpg")
      File.write(input, JSON.generate([{ id: "2251", name: "Mark Latham", src: src }]))
      File.write(photo, "existing")

      expect { described_class.new(input, dir).run }.to raise_error(/File already exists/)
      expect(File.read(photo)).to eq("existing")
    end
  end
end
