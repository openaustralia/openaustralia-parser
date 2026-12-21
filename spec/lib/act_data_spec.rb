# frozen_string_literal: true

require "spec_helper"
require "csv"

RSpec.describe "data/act" do # rubocop:disable RSpec/DescribeClass
  let(:members) { CSV.read("data/act/members.csv", headers: true) }
  let(:ceremonies) { CSV.read("data/act/swearing-in.csv", headers: true) }

  it "tracks Craig Duby's party changes from the Assembly record" do
    periods = members.select { |row| row["act id"] == "3" }
    expect(periods.first["date ceased to be a member"]).to eq("3.12.1989")
    expect(periods.drop(1).map { |row| row.values_at("party", "date of election") }).to eq(
      [["Independents Group", "4.12.1989"], ["Hare-Clark Independence Party", "19.11.1991"]]
    )
  end

  it "dates Carmel Maher's move to the Independents Group to 4 December 1989" do
    periods = members.select { |row| row["act id"] == "10" }
    expect(periods.first["date ceased to be a member"]).to eq("3.12.1989")
    expect(periods.last.values_at("party", "date of election")).to eq(["Independents Group", "4.12.1989"])
  end

  it "distinguishes David Prowse's Independents Group and Independent periods" do
    periods = members.select { |row| row["act id"] == "13" }
    expect(periods.map { |row| row.values_at("party", "date of election", "date ceased to be a member") }).to eq(
      [["No Self-Government", "8.5.1989", "3.12.1989"],
       ["Independents Group", "4.12.1989", "30.4.1990"],
       ["Independent", "1.5.1990", "30.7.1990"],
       ["Canberra Liberals", "31.7.1990", "15.2.1992"]]
    )
  end

  def affiliations(id)
    members.select { |row| row["act id"] == id }.map { |row| row.values_at("party", "date of election") }
  end

  it "distinguishes Trevor Kaine's two independent periods and named groups" do
    expect(affiliations("8").last(4)).to eq(
      [["Independent", "13.5.1998"], ["United Canberra Party", "30.7.1998"],
       ["Independent", "30.6.2001"], ["Kaine Independent Group", "13.8.2001"]]
    )
  end

  it "tracks Michael Moore and Helen Szuty under their elected group names" do
    group = ["Michael Moore Independent Group", "20.3.1992"]
    expect(affiliations("25")).to eq([group])
    expect(affiliations("11").last(4)).to eq(
      [["Independent", "24.10.1989"], group, ["Moore Independents", "2.3.1995"], ["Independent", "10.9.2001"]]
    )
  end

  it "tracks Osborne and Rugendyke through their joint and individual groups" do
    shared = [["Osborne Independent Group", "17.3.1998"], ["Independent", "15.2.1999"]]
    expect(affiliations("29").last(3)).to eq([*shared, ["Paul Osborne", "13.8.2001"]])
    expect(affiliations("37")).to eq([*shared, ["Dave Rugendyke", "13.8.2001"]])
  end

  it "uses the Assembly record for Nolan, Cross and Mulcahy" do
    expect(affiliations("12").last(2)).to eq([["Independent", "17.10.1991"], ["New Conservative Group", "19.11.1991"]])
    expect(affiliations("41").last).to eq(["Independent", "23.9.2002"])
    expect(affiliations("50").last(2)).to eq(
      [["Independent", "10.12.2007"], ["Richard Mulcahy Canberra Party", "27.6.2008"]]
    )
  end

  it "records the changes for Kikkert, Cain, Castley and Emerson" do
    expect(affiliations("71").last(2)).to eq([["Independent", "10.9.2024"], ["Family First", "24.9.2024"]])
    expect(affiliations("84").last).to eq(["Independent", "28.11.2026"])
    expect(affiliations("85").last).to eq(["Independent", "3.6.2026"])
    expect(affiliations("94").last).to eq(["Independent", "5.2.2025"])
  end

  it "distinguishes Connolly's resignation from Le Couteur's election departure" do
    exits = members.to_h { |row| [row["member id"], row.values_at("date ceased to be a member", "reason")] }
    expect(exits.fetch("10000183")).to eq(["19.2.1996", "resigned"])
    expect(exits.fetch("10000591")).to eq(["20.10.2012", "general_election"])
  end

  it "records Laura Nuttall's countback separately from her affirmation" do
    member = members.find { |row| row["name"] == "Laura Nuttall" }
    expect(member["date of election"]).to eq("28.11.2023")
    expect(ceremonies.find { |row| row["date"] == "29.11.2023" }["member ids"]).to eq(member["member id"])
  end

  it "links every sworn member to the period covering the ceremony" do
    periods = members.to_h { |row| [row["member id"], row] }
    ceremonies.each do |event|
      day = Date.strptime(event["date"], "%d.%m.%Y")
      event["member ids"].split.each do |id|
        member = periods.fetch(id)
        expect(member["chamber"]).to eq(event["chamber"])
        expect(Date.strptime(member["date of election"], "%d.%m.%Y")).to be <= day
        finish = member["date ceased to be a member"]
        expect(Date.strptime(finish, "%d.%m.%Y")).to be >= day if finish
      end
    end
  end
end
