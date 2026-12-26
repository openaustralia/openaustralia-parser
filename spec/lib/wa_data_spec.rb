# frozen_string_literal: true

require "spec_helper"
require "csv"

RSpec.describe "data/wa" do # rubocop:disable RSpec/DescribeClass
  let(:members) { CSV.read("data/wa/members.csv", headers: true) }
  let(:people) { CSV.read("data/wa/people.csv", headers: true) }

  def sitting(date)
    members.select do |row|
      finish = row["date ceased to be a member"]
      Date.strptime(row["date of election"], "%d.%m.%Y") <= date && (!finish || Date.strptime(finish, "%d.%m.%Y") >= date)
    end
  end

  it "uses unique register and service ids with a matching name for each row" do
    names = people.to_h { |row| [row["wa id"], "#{row['first name']} #{row['last name']}"] }
    expect(names.size).to eq(people.size)
    expect(members["member id"].uniq.size).to eq(members.size)
    expect(members["wa id"].uniq.sort).to eq(names.keys.sort)
    members.each do |row|
      expect(row["name"]).to eq(names.fetch(row["wa id"]))
      expect((row["member id"].to_i - 8_000_000) / 10 * 10).to eq(row["wa id"].to_i)
    end
  end

  it "covers both houses before and after the change to statewide Council elections" do
    [Date.new(2021, 6, 1), Date.new(2025, 6, 1)].each do |date|
      houses = sitting(date).group_by { |row| row["chamber"] }
      expect(houses["Legislative Assembly"].map { |r| r["electorate"] }.uniq.size).to eq(59)
      expect(houses["Legislative Council"].size).to eq(date.year == 2021 ? 36 : 37)
    end
  end

  it "gives every period overlapping 1970 onwards a party" do
    expect(members.select do |row|
      finish = row["date ceased to be a member"]
      (!finish || Date.strptime(finish, "%d.%m.%Y") >= Date.new(1970, 1, 1)) && row["party"].to_s.strip.empty?
    end).to be_empty
  end

  it "includes members elected before the cutoff who were still sitting in 1970" do
    cash = sitting(Date.new(1970, 1, 1)).select { |r| r["electorate"] == "Mirrabooka" }
    expect(cash.map { |r| [r["name"], r["party"]] }).to eq([["Earl Douglas Cash", "Liberal"]])
  end

  it "keeps consecutive party periods in the same seat contiguous" do
    members.group_by { |r| r["wa id"] }.each_value do |rows|
      rows.each_cons(2) do |before, after|
        next unless after["type of election"] == "changed_party"

        expect(before["reason"]).to eq("changed_party")
        expect(before.values_at("chamber", "electorate")).to eq(after.values_at("chamber", "electorate"))
        expect(Date.strptime(before["date ceased to be a member"], "%d.%m.%Y") + 1)
          .to eq(Date.strptime(after["date of election"], "%d.%m.%Y"))
      end
    end
  end

  it "dates the WA party rename independently of polling and Council term dates" do
    ids = %w[990 1060 1700 2630 3460 3980 5000 500130 501950]
    [27, 28].each do |day|
      rows = sitting(Date.new(1974, 7, day)).select { |row| ids.include?(row["wa id"]) }
      expect(rows.map { |row| row["party"] }).to eq([day == 27 ? "Country Party" : "National Country"] * ids.size)
    end
  end

  it "tracks the different destinations of National Country members in 1985" do
    parties = [28, 29].map do |day|
      rows = sitting(Date.new(1985, 1, day)).select { |r| %w[1060 1700 2630 3980].include?(r["wa id"]) }
      rows.to_h { |r| [r["wa id"], r["party"]] }
    end
    expect(parties.first.values).to eq(["National Country"] * 4)
    expect(parties.last).to eq("1060" => "Liberal", "1700" => "Nationals WA", "2630" => "Liberal", "3980" => "Liberal")
  end

  it "keeps party dates explicitly given in the register" do
    starts = members.to_h { |row| [row["member id"], row["date of election"]] }
    expect(starts).to include("8003464" => "3.11.1978", "8101164" => "21.4.1996")
  end

  it "includes the Independent period before Anthony Fels joined Family First" do
    rows = members.select { |row| row["wa id"] == "100830" }
    expect(rows.map { |row| row.values_at("party", "date of election") }).to eq(
      [["Liberal", "22.5.2005"], ["Independent", "1.8.2008"], ["Family First", "6.9.2008"]]
    )
  end

  it "links the swearing-in record to the correct chamber on the ceremony date" do
    CSV.foreach("data/wa/swearing-in.csv", headers: true) do |event|
      rows = sitting(Date.strptime(event["date"], "%d.%m.%Y"))
      ids = rows.select { |row| row["chamber"] == event["chamber"] }.map { |row| row["member id"] }
      expect(event["member ids"].split - ids).to be_empty
    end
  end

  it "uses the Speaker's designations for Hendy Cowan in Merredin" do
    rows = members.select { |row| row["wa id"] == "990" && row["electorate"] == "Merredin" }
    expect(rows.map { |row| row.values_at("party", "date of election") }).to eq(
      [["National Country", "19.2.1977"], ["Independent", "28.8.1978"], ["Nationals WA", "12.10.1978"]]
    )
  end

  it "dates Matt Stephens's Independent service from the Speaker's ruling" do
    rows = members.select { |row| row["wa id"] == "5000" && row["electorate"] == "Stirling" }
    expect(rows.map { |row| row.values_at("party", "date of election") }).to eq(
      [["Country Party", "20.2.1971"], ["National Country", "28.7.1974"],
       ["Independent", "23.8.1978"], ["Nationals WA", "12.10.1978"]]
    )
  end

  it "records Dadour as Independent from the Speaker's acknowledgement on 13 October 1983" do
    parties = [12, 13].map do |day|
      sitting(Date.new(1983, 10, day)).find { |row| row["wa id"] == "1130" }["party"]
    end
    expect(parties).to eq(%w[Liberal Independent])
  end

  it "keeps Sandy Lewis with the Liberals after his 1986 return through retirement" do
    rows = members.select { |row| row["wa id"] == "2960" && row["chamber"] == "Legislative Council" }
    expect(rows.map { |row| row.values_at("party", "date ceased to be a member") }).to eq(
      [["Liberal", "30.3.1986"], ["Independent", "27.10.1986"], ["Liberal", "21.5.1989"]]
    )
  end

  it "records Ron Thompson as Independent by the 18 October 1977 debate" do
    row = sitting(Date.new(1977, 10, 18)).find { |member| member["wa id"] == "502300" }
    expect(row["party"]).to eq("Independent")
  end

  it "dates Tom Helm's change from Labor to Independent to 27 July 2000" do
    parties = [26, 27].map do |day|
      sitting(Date.new(2000, 7, day)).find { |member| member["wa id"] == "101100" }["party"]
    end
    expect(parties).to eq(%w[Labor Independent])
  end

  it "uses the Assembly digest designation for Jack Skidmore in Swan" do
    row = sitting(Date.new(1981, 10, 15)).find { |member| member["wa id"] == "4830" }
    expect(row["party"]).to eq("Independent Labor")
  end

  it "keeps separate transitions for Gardiner and Trenorden" do
    parties = [5, 6].map do |day|
      sitting(Date.new(2012, 12, day)).to_h { |row| [row["wa id"], row["party"]] }.values_at("5370", "100720")
    end
    expect(parties).to eq([["Independent", "Nationals WA"], ["Independent", "Independent"]])
  end

  it "links Catania's August questions to his Independent period" do
    rows = [13, 19, 28, 29].map do |day|
      sitting(Date.new(2009, 8, day)).find { |row| row["wa id"] == "780" }
    end
    expect(rows.map { |row| row["member id"] }).to eq(%w[8000785 8000785 8000785 8000784])
    expect(rows.map { |row| row["party"] }).to eq((["Independent"] * 3) + ["Nationals WA"])
  end

  it "keeps Beard's intervening week separate" do
    rows = members.select { |row| row["wa id"] == "8790" }
    expect(rows.map { |row| row.values_at("party", "date of election") }).to eq(
      [["Nationals WA", "17.9.2022"], ["Independent", "31.10.2023"], ["Liberal", "7.11.2023"]]
    )
  end

  it "keeps Thomas McNeil's Independent period between his two party affiliations" do
    rows = members.select { |row| row["wa id"] == "501730" }
    expect(rows.map { |row| row.values_at("member id", "party") }).to eq(
      [["8501732", "National Country"], ["8501734", "Independent"], ["8501733", "Nationals WA"]]
    )
  end

  it "distinguishes election, appointment, recount and disqualification" do
    rows = members.to_h { |row| [row["member id"], row] }
    expect(rows.fetch("8000021").values_at("type of election", "reason")).to eq(
      %w[general_election general_election_standing]
    )
    expect(rows.fetch("8501252")["type of election"]).to eq("by_election")
    expect(rows.fetch("8004183")["type of election"]).to eq("appointed")
    expect(rows.fetch("8100172")["type of election"]).to be_nil
    expect(rows.fetch("8100153")["reason"]).to eq("disqualified")
  end

  it "excludes recorded absences from Council ceremonies" do
    rolls = CSV.read("data/wa/swearing-in.csv", headers: true).select { |row| row["chamber"] == "Legislative Council" }
    ids = rolls.to_h { |row| [row["date"], row["member ids"].split] }
    expect(ids.fetch("15.7.1971")).not_to include("8500972")
    expect(ids.fetch("24.5.1977")).not_to include("8500782")
    expect(ids.fetch("3.4.2025")).to include("8100342")
  end

  it "links supplemental evidence to existing periods only" do
    sources = CSV.read("data/wa/sources.csv", headers: true)
    expect(sources["member id"] - members["member id"]).to be_empty
  end
end
