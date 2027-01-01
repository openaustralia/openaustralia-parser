# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../lib/state_people_csv"

RSpec.describe StatePeopleCsv do
  let(:directory) { Dir.mktmpdir }
  let(:path) { File.join(directory, "people.csv") }
  let(:person) { Struct.new(:id, :title, :first_name, :last_name) }
  let(:people) { [person.new(1, "Mr", "Samuel", "Example"), person.new(2, nil, "Alex", "Example")] }

  after { FileUtils.rm_rf(directory) }

  describe ".write" do
    context "without an earlier file" do
      before { described_class.write(path, "vic id", people) }

      it "heads the file with dob" do
        expect(File.readlines(path).first.chomp).to eq("vic id,title,first name,last name,dob")
      end

      it "leaves a blank dob off the end" do
        expect(File.readlines(path)[1].chomp).to eq("1,Mr,Samuel,Example")
      end
    end

    context "with an earlier file" do
      before do
        File.write(path, "vic id,title,first name,last name,dob\n2,,Alex,Example,1901-02-03\n")
        described_class.write(path, "vic id", people)
      end

      it "keeps each person's dob" do
        expect(File.readlines(path)[2].chomp).to eq("2,,Alex,Example,1901-02-03")
      end
    end
  end
end
