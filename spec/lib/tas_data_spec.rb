# frozen_string_literal: true

require "spec_helper"
require "csv"

RSpec.describe "data/tas" do # rubocop:disable RSpec/DescribeClass
  it "uses 19 March 1991 for both sides of Peter McKay's party change" do
    periods = CSV.read("data/tas/members.csv", headers: true).select { |row| row["tas id"] == "2" }
    expect(periods.map { |row| row["party"] }).to eq(["Independent", "Liberal Party"])
    expect(periods.first["date ceased to be a member"]).to eq("19.3.1991")
    expect(periods.last["date of election"]).to eq("19.3.1991")
  end

  it "records Peter McKay's retirement on 28 August 1999" do
    period = CSV.read("data/tas/members.csv", headers: true).find { |row| row["member id"] == "9000023" }
    expect(period.values_at("date ceased to be a member", "reason")).to eq(["28.8.1999", "retired"])
  end

  it "keeps Geoff Squibb's resignation separate from his return to Mersey" do
    periods = CSV.read("data/tas/members.csv", headers: true).select { |row| row["tas id"] == "10" }
    expect(periods.map { |row| row["electorate"] }).to eq(%w[Mersey Mersey])
    expect(periods.first.values_at("date ceased to be a member", "reason")).to eq(["1.5.1997", "resigned"])
    expect(periods.last.values_at("date of election", "type of election")).to eq(["31.5.1997", "general_election"])
  end

  it "distinguishes the two kinds of Council election on 31 May 1997" do
    members = CSV.read("data/tas/members.csv", headers: true)
    types = members.select { |row| row["date of election"] == "31.5.1997" }
                   .to_h { |row| [row["electorate"], row["type of election"]] }
    expect(types).to include("Mersey" => "general_election", "Leven" => "by_election")
  end

  it "records Nic Street's later swearing-in separately from the opening" do
    events = CSV.read("data/tas/swearing-in.csv", headers: true)
    may = events.select { |row| row["date"].end_with?(".5.2024") && row["member ids"].split.include?("9001053") }
    expect(may.map { |row| row["date"] }).to eq(["28.5.2024"])
  end

  it "identifies the members sworn in the House at the 1998 opening" do
    events = CSV.read("data/tas/swearing-in.csv", headers: true)
    opening = events.find { |row| row["date"] == "6.10.1998" }
    expect(opening["member ids"].split).to match_array((21..45).map { |id| (9_000_001 + (id * 10)).to_s })
  end

  it "links the May 2022 oaths to the Council periods for Rattray, Willie and Harriss" do
    events = CSV.read("data/tas/swearing-in.csv", headers: true)
    event = events.find { |row| row["date"] == "24.5.2022" }
    expect(event["member ids"].split).to contain_exactly("9000703", "9001062", "9001282")
  end
end
