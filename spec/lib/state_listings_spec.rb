# frozen_string_literal: true

require "open3"
require "state_listings"

RSpec.describe StateListings do
  it "reports a missing optional downloader before loading its adapter" do
    allow(File).to receive(:file?).and_call_original
    allow(File).to receive(:file?).with(%r{/wa_pdf_day.rb\z}).and_return(false)
    listings = described_class.new("unused", nil)
    expect { listings.scan("wa") }.to raise_error(ArgumentError, /wa Hansard is unavailable.*wa_pdf_day/)
  end

  it "leaves NT Hansard to be run by hand" do
    expect { described_class.new("unused", nil).scan("nt") }.to raise_error(ArgumentError, /nt Hansard runs by hand only/)
  end

  it "opens script/console without requiring optional state downloaders" do
    script = File.expand_path("../../script/console", __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, script, stdin_data: "exit\n")
    expect(status).to be_success, output
  end
end
