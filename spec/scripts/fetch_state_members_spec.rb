# frozen_string_literal: true

require "spec_helper"
require_relative "../../fetch-sa-members"
require_relative "../../fetch-vic-members"
require_relative "../../fetch-wa-members"

{ "sa" => [FetchSaMembers, SaMembersFetcher], "vic" => [FetchVicMembers, VicMembersFetcher],
  "wa" => [FetchWaMembers, WaMembersFetcher] }.each do |state, (script, fetcher)|
  RSpec.describe script do
    before do
      allow(fetcher).to receive(:new).and_return(instance_double(fetcher, fetch: [[], []]))
      allow(fetcher).to receive(:write)
    end

    it "writes to tmp/#{state}-data by default" do
      expect { described_class.new([]).run }.to output(%r{tmp/#{state}-data}).to_stdout
      expect(fetcher).to have_received(:write).with("tmp/#{state}-data", [], [])
    end

    it "writes to the folder it is given" do
      expect { described_class.new(["tmp/example"]).run }.to output(%r{tmp/example}).to_stdout
      expect(fetcher).to have_received(:write).with("tmp/example", [], [])
    end
  end
end
