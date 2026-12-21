# frozen_string_literal: true

require "open3"
require "state_listings"

RSpec.describe StateListings do
  it "opens script/console without requiring optional state downloaders" do
    script = File.expand_path("../../script/console", __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, script, stdin_data: "exit\n")
    expect(status).to be_success, output
  end
end
