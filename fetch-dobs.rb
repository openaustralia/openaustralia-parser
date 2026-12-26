#!/usr/bin/env ruby
# frozen_string_literal: true

require "csv"
require "date"
require "net/http"
require "nokogiri"
require "optparse"
require "uri"
require_relative "find-state-duplicates"

# Fills the dob column in data/<state>/people.csv for people in name matches that find-state-duplicates.rb hasn't
# settled, from each member's page on the parliament's website. Tasmania's site refuses scripts, and the ACT's pages
# give no date, so those are entered by hand. Fills only a blank dob, and only with a full date.
class DobFetcher
  STATES = %w[nsw vic wa sa].freeze
  USER_AGENT = "Mozilla/5.0 (OpenAustralia data check; polite rate)"
  URLS = {
    "nsw" => "https://search.parliament.nsw.gov.au/s/cache?collection=pon1~ds-pims-members&url=https%%3A%%2F%%2Fponsw%%2Fmember%%2F%<id>d&profile=members-%<profile>s",
    "vic" => "https://www.parliament.vic.gov.au/members/%<id>d",
    "wa" => "https://www.parliament.wa.gov.au/parliament/library/mphistoricaldata.nsf/viewMemberFMID/%<id>d?OpenDocument",
    "sa" => "https://www.parliament.sa.gov.au/Search/Member?type=member&id=%<id>d"
  }.freeze
  # Stops a state's run: the site has started refusing requests, and asking again only prolongs it.
  class Refused < StandardError; end

  # The early WA officeholders with local ids, who have no register page.
  WA_LOCAL_IDS = (900_010..900_450)

  def self.parse_args(args)
    options = { data_dir: File.join(__dir__, "data"), states: STATES, dry_run: false, delay: 3.0 }
    OptionParser.new do |opts|
      opts.banner = "Usage: fetch-dobs.rb [options]"
      opts.on("--state=STATE", STATES, "Only this state (default #{STATES.join(', ')})") { |state| options[:states] = [state] }
      opts.on("--data-dir=PATH", "Folder holding the state folders (default data)") { |path| options[:data_dir] = path }
      opts.on("--dry-run", "Print the dates found without saving them") { options[:dry_run] = true }
      opts.on("--delay=SECONDS", Float, "Wait between pages (default 3)") { |seconds| options[:delay] = seconds }
    end.parse!(args)
    options
  end

  # A full date written as "15 February 1885", with or without a weekday in front, or nil.
  def self.full_date(text)
    match = text.to_s.strip.match(/\A(?:[A-Z][a-z]{2} )?(\d{1,2} [A-Z][a-z]+ \d{4})\z/)
    Date.strptime(match[1], "%d %B %Y") if match
  rescue Date::Error
    nil
  end

  # The date of birth on a member's page, by state, or nil when the page gives none or only part of one. NSW pads a
  # year or month alone to the 1st, so a date on the 1st there is taken as partial.
  def self.parse(state, body)
    text = case state
           when "nsw" then body[%r{<DateOfBirth>([^<]*)</DateOfBirth>}, 1]
           when "vic" then body[/Born:\s*(\d{1,2} [A-Z][a-z]+ \d{4})/, 1]
           when "wa" then wa_dob(Nokogiri::HTML(body))
           when "sa" then sa_dob(Nokogiri::HTML(body))
           end
    date = full_date(text)
    date unless state == "nsw" && date&.day == 1
  end

  # The register's row has the label, an empty cell, then the date.
  def self.wa_dob(page)
    page.at_xpath('//label[@for="BirthDate"]/ancestor::td[1]/following-sibling::td[2]')&.text
  end

  # The profile's "Date of Birth" field, or else a "Born 3 March 1850" in its activities.
  def self.sa_dob(page)
    label = page.css(".detail-label").find { |node| node.text.strip == "Date of Birth" }
    field = label&.at_xpath('following-sibling::div[contains(@class, "detail-value")][1]')&.text
    field || page.css(".detail-value").map(&:text).join("\n")[/\bBorn (?:on )?(\d{1,2} [A-Z][a-z]+ \d{4})\b/, 1]
  end

  # Writes each date into the dob column of the person's row, leaving every other line as it is.
  def self.write(path, id_column, dobs)
    lines = File.readlines(path)
    header = CSV.parse_line(lines.first)
    id_index = header.index(id_column)
    dob_index = header.index("dob") or raise ArgumentError, "#{path} has no dob column"
    lines.each_with_index do |line, i|
      next if i.zero? || line.start_with?("#")

      row = CSV.parse_line(line)
      dob = row && dobs[row[id_index].to_i]
      next if dob.nil? || !row[dob_index].to_s.empty?

      commas = row.size > dob_index ? 0 : dob_index - row.size + 1
      lines[i] = "#{line.chomp}#{',' * commas}#{dob.iso8601}\n"
    end
    File.write(path, lines.join)
  end

  def initialize(data_dir:, states:, dry_run:, delay:, clients: {})
    @data_dir = data_dir
    @states = states
    @dry_run = dry_run
    @delay = delay
    @clients = clients
  end

  def run
    wanted.each do |state, people|
      dobs = {}
      begin
        people.sort.each do |id, name|
          dob = fetch(state, id)
          puts "#{state} #{id} #{name}: #{dob ? dob.iso8601 : 'no full date of birth on the page'}"
          dobs[id] = dob if dob
        end
      rescue Refused => e
        puts "#{state}: stopping, #{e.message}. Saving the #{dobs.size} found so far."
      end
      self.class.write(File.join(@data_dir, state, "people.csv"), "#{state} id", dobs) unless @dry_run || dobs.empty?
    end
  ensure
    @clients.each_value do |client|
      client.close
    rescue StandardError => e
      puts "Couldn't close the browser: #{e.message}"
    end
  end

  # Each state's people in an unsettled full-name or middle-name match who have no dob yet, as { state => { id => name } }.
  def wanted
    people = Hash.new { |h, k| h[k] = {} }
    StateDuplicates::ID_OFFSETS.each_key do |state|
      next unless File.exist?(File.join(@data_dir, state, "people.csv"))

      StateDuplicates.new(data_dir: @data_dir, state: state).matches.each do |m|
        next if m.kind == "surname only" || m.settled?

        people[state][m.state_id] = m.state_name if m.state_dob.nil?
        people[m.other][m.other_id] = m.other_name if m.other != "federal" && m.other_dob.nil?
      end
    end
    people.slice(*@states)
  end

  private

  def fetch(state, id)
    return nil if state == "wa" && WA_LOCAL_IDS.cover?(id)

    sleep(@delay)
    if state == "nsw"
      %w[former current].each do |profile|
        dob = self.class.parse(state, http_get(format(URLS[state], id: id, profile: profile)))
        return dob if dob
      end
      nil
    else
      self.class.parse(state, body(state, format(URLS[state], id: id)))
    end
  rescue Refused
    raise
  rescue StandardError => e
    puts "#{state} #{id}: #{e.class}: #{e.message}"
    nil
  end

  def body(state, url)
    case state
    when "vic" then http_get(url)
    when "wa" then checked(url, *client("wa") { WaChromeClient.new }.get(url))
    when "sa" then checked(url, *client("sa") { SaChromeClient.new }.get(url))
    end
  end

  def checked(url, status, body)
    raise Refused, "#{url} answered #{status}" if [403, 429].include?(status.to_i)

    body
  end

  def client(state)
    @clients[state] ||= begin
      require_relative "lib/#{state}_chrome_client"
      yield
    end
  end

  def http_get(url, redirects = 3)
    uri = URI(url)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 30, read_timeout: 60) do |http|
      http.get(uri.request_uri, "User-Agent" => USER_AGENT)
    end
    if response.is_a?(Net::HTTPRedirection) && redirects.positive?
      target = URI.join(url, response["location"])
      raise "#{url} redirected to another site, #{target.host}" unless target.host == uri.host

      return http_get(target.to_s, redirects - 1)
    end
    raise Refused, "#{url} answered #{response.code}" if %w[403 429].include?(response.code)
    raise "#{url} answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response.body.to_s.dup.force_encoding(Encoding::UTF_8)
  end
end

DobFetcher.new(**DobFetcher.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
