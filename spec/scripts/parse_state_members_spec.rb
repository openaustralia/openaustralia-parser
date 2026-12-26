# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../parse-state-members"
require "nokogiri"
require "tmpdir"

# Reads the real data files, so a mistake in one fails here before it is published.
RSpec.describe ParseStateMembers do
  let(:output_dir) { Dir.mktmpdir }

  before { capture_stdout_and_stderr { described_class.new(["--output-dir=#{output_dir}"]).run } }

  after { FileUtils.remove_entry(output_dir) }

  def ids(name, element)
    Dir[File.join(output_dir, "*", name)].flat_map { |path| Nokogiri::XML(File.read(path)).xpath("//#{element}/@id").map(&:value) }
  end

  it "writes every state, with member and electorate ids that never clash" do
    expect(Dir.children(output_dir)).to match_array(StateDuplicates::ID_OFFSETS.keys)
    [ids("members.xml", "member"), ids("divisions.xml", "division")].each { |all| expect(all.uniq.size).to eq(all.size) }
  end

  it "gives every term a person" do
    expect(ids("people.xml", "office")).to match_array(ids("members.xml", "member"))
  end
end
