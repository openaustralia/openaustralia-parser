# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "webmock/rspec"
require_relative "../../adapters/nt_state_listings"

RSpec.describe NtStateListings do
  let(:root) { Dir.mktmpdir }
  let(:source) { described_class.new(root) }
  let(:writer) { instance_double(NtHansardDays, write: {}) }
  let(:record) do
    { "handle" => handle, "title" => "Draft Daily Hansard - Day 1 - 13 October 2026", "start_date" => "2026-10-13T00:00:00.000Z",
      "modified" => "2026-10-14", "bitstreamuuid" => "sample", "pdfpath" => "ts/sample/draft.pdf",
      "metadata" => JSON.generate("Date" => ["2026-10-13"], "Collection" => ["15th Assembly 2024 -"],
                                  "License" => [described_class::LICENCE], "Use" => ["CC BY 4.0"],
                                  "Copyright owner" => ["Legislative Assembly of the Northern Territory"]) }
  end
  # Runs each download as it is offered.
  let(:plan) do
    Class.new do
      attr_reader :offers

      def listing(_label) = yield

      def offer(date, folder, _version, draft:)
        (@offers ||= []) << [date, folder, draft]
        yield
      end
    end.new
  end

  def handle = "https://hdl.handle.net/10070/123456"

  before do
    allow(source).to receive(:sleep)
    allow(NtHansardDays).to receive(:new).and_return(writer)
    stub_request(:post, "#{described_class::SITE}/api/search")
      .to_return(body: JSON.generate("success" => true, "total" => 1, "results" => [{ "handle" => handle, "haspdfdocument" => true }]))
    stub_request(:get, "#{described_class::LICENCE}legalcode.txt").to_return(body: "CC BY 4.0 terms")
    stub_request(:get, "#{described_class::STORAGE}ts/sample/draft.pdf").to_return(body: "%PDF-1.7\nsample")
  end

  after { FileUtils.remove_entry(root) }

  # Answers with the record as it is first listed, then as it is when downloaded.
  def answer(*changes)
    stub_request(:get, "#{described_class::SITE}/api/full_record").with(query: { handle: "10070/123456" })
                                                                  .to_return(*changes.map { |change| { body: JSON.generate("success" => true, "results" => [record.merge(change)]) } })
  end

  it "saves and parses a day whose related items differ between requests" do
    answer({ "related" => ["one"] }, { "related" => ["another"] })
    source.offer_days(plan)
    expect(plan.offers).to eq([[Date.new(2026, 10, 13), NtHansardDays::HOUSE_FOLDER, true]])
    expect(writer).to have_received(:write).with(having_attributes(date: Date.new(2026, 10, 13), draft: true))
  end

  it "stops when a new version is published during the download" do
    answer({}, { "modified" => "2026-10-15" })
    expect { source.offer_days(plan) }.to raise_error(described_class::Error, /Record changed/)
    expect(writer).not_to have_received(:write)
  end
end
