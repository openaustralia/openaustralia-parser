# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../fetch-dobs"
require "tmpdir"
require "webmock/rspec"
require_relative "../../lib/sa_chrome_client"
require_relative "../../lib/wa_chrome_client"

RSpec.describe DobFetcher do
  describe ".parse" do
    it "reads the NSW member XML" do
      expect(described_class.parse("nsw", "<DateOfBirth>Sun 15 February 1885</DateOfBirth>")).to eq(Date.new(1885, 2, 15))
    end

    it "reads a Victorian profile" do
      expect(described_class.parse("vic", "<p>Born: 21 July 1803 (Kennington, Surrey, England)</p>")).to eq(Date.new(1803, 7, 21))
    end

    it "reads the WA register" do
      body = %(<table><tr><td class="label"><label for="BirthDate">Date of Birth</label></td>\n<td></td>\n<td>27 April 1866</td></tr></table>)
      expect(described_class.parse("wa", body)).to eq(Date.new(1866, 4, 27))
    end

    it "reads a South Australian profile's date of birth" do
      body = %(<div class="detail-label">Date of Birth</div>\n  <div class="detail-value">05 April 1863</div>)
      expect(described_class.parse("sa", body)).to eq(Date.new(1863, 4, 5))
    end

    it "reads a South Australian profile's activities" do
      expect(described_class.parse("sa", %(<div class="detail-value">Born 3 March 1850 at Adelaide</div>))).to eq(Date.new(1850, 3, 3))
    end

    it "takes an NSW date on the 1st as partial" do
      expect(described_class.parse("nsw", "<DateOfBirth>Thu 01 January 1789</DateOfBirth>")).to be_nil
    end

    it "ignores an impossible date" do
      expect(described_class.parse("vic", "Born: 30 February 1850")).to be_nil
    end

    it "gives nil for a page with no date of birth" do
      expect(described_class.parse("wa", "<p>No register entry</p>")).to be_nil
    end

    it "ignores a year alone" do
      expect(described_class.parse("sa", %(<div class="detail-value">Born circa 1815</div>))).to be_nil
    end
  end

  describe ".write" do
    let(:directory) { Dir.mktmpdir }
    let(:path) { File.join(directory, "people.csv") }

    before do
      File.write(path, "nsw id,title,first name,last name,dob\n1,Mr,Samuel,Example\n2,,Alex,Example,\n3,Ms,Jo,Example,1900-01-02\n")
      described_class.write(path, "nsw id", { 1 => Date.new(1901, 2, 3), 2 => Date.new(1902, 3, 4), 3 => Date.new(1999, 1, 1) })
    end

    after { FileUtils.rm_rf(directory) }

    it "adds the date to a row without a dob" do
      expect(File.readlines(path)[1]).to eq("1,Mr,Samuel,Example,1901-02-03\n")
    end

    it "fills a blank dob" do
      expect(File.readlines(path)[2]).to eq("2,,Alex,Example,1902-03-04\n")
    end

    it "keeps a dob already there" do
      expect(File.readlines(path)[3]).to eq("3,Ms,Jo,Example,1900-01-02\n")
    end
  end

  describe ".parse_args" do
    it "reads every option" do
      expect(described_class.parse_args(%w[--state=vic --data-dir=/x --dry-run --delay=0.5]))
        .to include(states: ["vic"], data_dir: "/x", dry_run: true, delay: 0.5)
    end
  end

  describe "#run" do
    let(:directory) { Dir.mktmpdir }
    let(:vic_url) { "https://www.parliament.vic.gov.au/members/2" }
    let(:nsw_url) { "https://search.parliament.nsw.gov.au/s/cache" }
    let(:fetcher) { described_class.new(data_dir: directory, states: %w[nsw vic], dry_run: false, delay: 0) }

    def people_file(state) = File.join(directory, state, "people.csv")

    # A fictional member, Samuel Example, who sat in both NSW and Victoria.
    def add_state(state)
      FileUtils.mkdir_p(File.join(directory, state))
      File.write(people_file(state), "#{state} id,title,first name,last name,dob\n2,Mr,Samuel,Example,\n")
      File.write(File.join(directory, state, "members.csv"), <<~CSV)
        member id,#{state} id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
        1,2,Samuel Example,Legislative Assembly,,,1.1.1950,,1.1.1954,
      CSV
    end

    before do
      File.write(File.join(directory, "people.csv"), "person count,aph id,name,birthday,alt name\n")
      File.write(File.join(directory, "representatives.csv"), "name,Date of election,Date ceased to be a Member\n")
      File.write(File.join(directory, "senators.csv"), "name,Date of election,Date ceased to be a Member\n")
      File.write(File.join(directory, "person-links.csv"), "person id,state,state id,name\n")
      %w[person-not-links.csv person-unsure.csv].each do |file|
        File.write(File.join(directory, file), "person id,state,state id,name,other name,evidence\n")
      end
      add_state("nsw")
      add_state("vic")
      stub_request(:get, nsw_url).with(query: hash_including("profile" => "members-former")).to_return(body: "<DateOfBirth>Thu 01 January 1789</DateOfBirth>")
      stub_request(:get, nsw_url).with(query: hash_including("profile" => "members-current")).to_return(body: "<DateOfBirth>Sun 15 February 1885</DateOfBirth>")
    end

    after { FileUtils.rm_rf(directory) }

    it "lists the people in unsettled matches" do
      expect(fetcher.wanted).to eq("nsw" => { 2 => "Samuel Example" }, "vic" => { 2 => "Samuel Example" })
    end

    context "with dates on both sites" do
      before do
        stub_request(:get, vic_url).to_return(status: 301, headers: { "Location" => "/members/samuel" })
        stub_request(:get, "https://www.parliament.vic.gov.au/members/samuel").to_return(body: "Born: 21 July 1903")
        allow($stdout).to receive(:puts)
        fetcher.run
      end

      it "tries NSW's current profile after the former one" do
        expect(File.read(people_file("nsw"))).to include("Example,1885-02-15")
      end

      it "follows a redirect" do
        expect(File.read(people_file("vic"))).to include("Example,1903-07-21")
      end
    end

    context "when a site refuses" do
      before { stub_request(:get, vic_url).to_return(status: 429) }

      it "stops that state" do
        expect { fetcher.run }.to output(/vic: stopping, .* answered 429/).to_stdout
      end
    end

    context "when a page redirects to another site" do
      before do
        stub_request(:get, vic_url).to_return(status: 302, headers: { "Location" => "https://example.com/members/2" })
        stub_request(:get, "https://example.com/members/2").to_return(body: "Born: 21 July 1903")
      end

      it "notes it without following" do
        expect { fetcher.run }.to output(/vic 2: RuntimeError: .* redirected to another site, example\.com/).to_stdout
        expect(WebMock).not_to have_requested(:get, "https://example.com/members/2")
      end
    end

    context "when a page fails" do
      before { stub_request(:get, vic_url).to_return(status: 500) }

      it "notes the error and goes on" do
        expect { fetcher.run }.to output(/vic 2: RuntimeError: .* answered 500/).to_stdout
      end
    end

    context "with no full date on either NSW profile" do
      before do
        stub_request(:get, nsw_url).with(query: hash_including("profile" => "members-current")).to_return(body: "")
        stub_request(:get, vic_url).to_return(body: "")
      end

      it "finds none" do
        expect { fetcher.run }.to output(/nsw 2 Samuel Example: no full date of birth/).to_stdout
      end
    end

    context "with a dry run" do
      let(:fetcher) { described_class.new(data_dir: directory, states: ["nsw"], dry_run: true, delay: 0) }

      it "saves nothing" do
        expect { fetcher.run }.to output(/1885-02-15/).to_stdout
        expect(File.read(people_file("nsw"))).not_to include("1885")
      end
    end

    context "with a browser client" do
      let(:client) { instance_double(SaChromeClient, get: [200, %(<div class="detail-value">Born 3 March 1850 at Adelaide</div>)]) }
      let(:fetcher) { described_class.new(data_dir: directory, states: ["sa"], dry_run: false, delay: 0, clients: { "sa" => client }) }

      before do
        add_state("sa")
        File.write(people_file("vic"), "vic id,title,first name,last name,dob\n2,Mr,Samuel,Example,1903-07-21\n")
        File.write(people_file("nsw"), "nsw id,title,first name,last name,dob\n2,Mr,Samuel,Example,1903-07-21\n")
        allow(client).to receive(:close).and_raise("gone")
      end

      it "reads the page through it, and closes it after" do
        expect { fetcher.run }.to output(/sa 2 Samuel Example: 1850-03-03\nCouldn't close the browser: gone/).to_stdout
      end

      it "stops when the site refuses" do
        allow(client).to receive(:get).and_return([429, "Too many requests"])
        expect { fetcher.run }.to output(/sa: stopping, .* answered 429/).to_stdout
      end
    end

    context "with a WA member" do
      let(:wa_page) { %(<table><tr><td><label for="BirthDate">Date of Birth</label></td><td></td><td>27 April 1866</td></tr></table>) }
      let(:fetcher) { described_class.new(data_dir: directory, states: ["wa"], dry_run: false, delay: 0) }

      before do
        add_state("wa")
        File.write(people_file("wa"), "wa id,title,first name,last name,dob\n900010,Mr,Samuel,Example,\n")
        File.write(File.join(directory, "wa", "members.csv"), <<~CSV)
          member id,wa id,name,chamber,electorate,party,date of election,type of election,date ceased to be a member,reason
          1,900010,Samuel Example,Legislative Council,,,1.1.1850,,1.1.1854,
        CSV
      end

      it "skips the page, which doesn't exist" do
        expect { fetcher.run }.to output(/wa 900010 Samuel Example: no full date of birth/).to_stdout
      end

      it "reads another WA member's page through a browser" do
        File.write(people_file("wa"), "wa id,title,first name,last name,dob\n3330,Mr,Samuel,Example,\n")
        File.write(File.join(directory, "wa", "members.csv"), "member id,wa id,name,chamber\n1,3330,Samuel Example,Legislative Assembly\n")
        browser = instance_double(WaChromeClient, get: [200, wa_page], close: nil)
        allow(WaChromeClient).to receive(:new).and_return(browser)
        expect { fetcher.run }.to output(/wa 3330 Samuel Example: 1866-04-27/).to_stdout
      end
    end
  end
end
