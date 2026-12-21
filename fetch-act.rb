#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

require "date"
require "fileutils"
require "net/http"
require "nokogiri"
require "optparse"
require "uri"

require_relative "lib/act_hansard_days"
require_relative "lib/configuration"

# Fetches the ACT Legislative Assembly's Hansard PDFs for the sitting days from FROM to TO, and writes each day's folder
# under <output-dir>/orig/act_legislative_assembly_debates/ (see lib/act_hansard_days.rb). Needs pdftohtml
# (poppler-utils).
#
# hansard.act.gov.au lists each year's sitting days on a page such as 11th-assembly/2025/debates(PDF).htm, linking
# one PDF a day: the final Weekly Hansard (20250506.pdf), or until it is out a proof (P251202.pdf, or tP261203.pdf for
# an edited proof). The PDFs are kept in <output-dir>/orig/act_pdfs/ and not fetched again under the same name.
class FetchAct
  class Error < StandardError; end

  SITE = "https://www.hansard.act.gov.au/hansard/"
  INDEX = "#{SITE}debates(PDF).htm".freeze
  USER_AGENT = "OpenAustralia.org.au (https://github.com/openaustralia/openaustralia-parser)"
  YEAR_PAGE = %r{\A(?:\d+(?:st|nd|rd|th)-assembly)/(\d{4})/debates\(PDF\)\.htm\z}
  # A final is named by its date, a proof by P, or tP for an edited proof, and the date without the century.
  PDF = /\A(?:(?<proof>t?P)(?<short>\d{6})|(?<long>\d{8}))\.pdf\z/i

  def self.run_cli
    config = Configuration.new
    Configuration.report_errors { yield config }
  rescue Error, SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
    abort "#{e.class}: #{e.message}"
  end

  def self.parse_date(text)
    case text
    when "today" then Date.today
    when "yesterday" then Date.today - 1
    else Date.iso8601(text)
    end
  end

  def self.parse_args(args, config: nil)
    options = { delay: 1.0, members: "data/act/members.csv" }
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: fetch-act.rb [--output-dir=DIR] FROM TO (dates as YYYY-MM-DD, today or yesterday)"
      opts.on("--output-dir=DIR", "Write under DIR/orig (default conf.xml_path)") { |dir| options[:output_dir] = dir }
      opts.on("--offline=DIR", "Read a saved copy of the Hansard site instead of fetching it") { |dir| options[:offline] = dir }
      opts.on("--delay=SECONDS", Float, "Wait this long before each request (default 1)") { |seconds| options[:delay] = seconds }
      opts.on("--members=CSV", "The members file to match speakers against (default data/act/members.csv)") do |path|
        options[:members] = path
      end
    end
    begin
      parser.parse!(args)
      abort parser.banner unless args.size == 2
      from, to = args.map { |arg| parse_date(arg) }
    rescue OptionParser::ParseError, Date::Error => e
      abort "#{e.class}: #{e.message}"
    end
    abort "FROM must not be after TO" if from > to
    abort "Delay must be non-negative" if options[:delay].negative?
    { output_dir: options[:output_dir] || (config || Configuration.new).xml_path, from: from, to: to, offline: options[:offline], delay: options[:delay],
      speakers: ActSpeakers.new(options[:members]) }
  end

  # days: an ActHansardDays, passed in by specs so they need no PDFs.
  def initialize(output_dir:, from:, to:, speakers:, delay: 1.0, days: nil, offline: nil)
    @offline = offline
    @orig = File.join(output_dir, "orig")
    @from = from
    @to = to
    @delay = delay
    @writer = days || ActHansardDays.new(output_dir: @orig, speakers: speakers)
  end

  def run
    failed = fetch.count { |_, problem| problem }
    exit 1 if failed.positive?
  end

  # Writes each sitting day in the range, and returns each day with what went wrong with it, or nil.
  def fetch
    days.map do |day|
      write_day(day)
      [day, nil]
    rescue ActHansardDays::Error, ActHansardParser::Error => e
      warn "#{day.date}: #{e.message}"
      [day, e.message]
    end
  end

  # The sitting days in the range, oldest first, each a final where the year's page links one.
  def days
    year_pages.uniq.flat_map { |page| listed(page) }
              .select { |day| day.date.between?(@from, @to) }
              .group_by(&:date).map { |_, versions| versions.min_by { |day| version_order(day) } }
              .sort_by(&:date)
  end

  # List all available PDF years once. A broken year must not block the rest.
  def offer_days(plan)
    candidates = []
    year_pages.uniq.each do |page|
      plan.listing(page) { candidates.concat(listed(page)) }
    end
    candidates.select { |day| day.date.between?(@from, @to) }.group_by(&:date).each_value do |versions|
      day = versions.min_by { |version| version_order(version) }
      plan.offer(day.date, ActHansardDays::HOUSE_FOLDER, day.url, draft: day.draft) { write_day(day, refresh: true) }
    end
  end

  private

  def write_day(day, refresh: false)
    day.pdf = save_pdf(day.url, refresh: refresh)
    unmatched = @writer.write(day)
    note = unmatched.empty? ? "" : " (not matched: #{unmatched.map { |name, n| "#{name} #{n}" }.join(', ')})"
    puts "#{day.date}#{' draft' if day.draft}#{note}"
  end

  def year_pages
    years = links(INDEX).filter_map do |href, _|
      match = YEAR_PAGE.match(href)
      [match[1].to_i, URI.join(INDEX, href).to_s] if match
    end
    raise Error, "No Assembly years found on #{INDEX}" if years.empty?

    years.filter_map { |year, page| page if year.between?(@from.year, @to.year) }
  end

  # Prefer a final to an edited proof, and an edited proof to the first proof.
  def version_order(day)
    return 0 unless day.draft

    File.basename(day.url).start_with?("tP") ? 1 : 2
  end

  def listed(page)
    entries = links(page).filter_map do |href, text|
      next unless href.match?(/\.pdf(?:[?#]|\z)/i)

      name = File.basename(URI(href).path)

      unless (match = PDF.match(name))
        warn "Skipped #{name} on #{page}: its name gives no date"
        next
      end
      date = match[:long] ? Date.strptime(match[:long], "%Y%m%d") : Date.strptime(match[:short], "%y%m%d")
      # The link reads as the day, such as "6 May".
      shown = text[/\d{1,2} [A-Z][a-z]+/]
      raise Error, "#{page} links #{name} as #{text.inspect}" if shown && shown != date.strftime("%-d %B")

      ActHansardDays::Day.new(date: date, draft: !match[:proof].nil?, url: URI.join(page, href).to_s, index: page)
    end
    raise Error, "No sitting days found on #{page}" if entries.empty?

    entries
  end

  def links(url)
    Nokogiri::HTML(request(url)).css("a[href]").map { |a| [a["href"].strip, a.text.gsub(/[[:space:]]+/, " ").strip] }
  end

  def save_pdf(url, refresh: false)
    folder = File.join(@orig, "act_pdfs")
    path = File.join(folder, File.basename(URI(url).path))
    return path if !refresh && !@offline && File.exist?(path) && File.binread(path, 5) == "%PDF-"

    pdf = request(url)
    raise Error, "Not a PDF: #{url}" unless pdf.start_with?("%PDF-")

    FileUtils.mkdir_p(folder)
    File.binwrite("#{path}.tmp", pdf)
    File.rename("#{path}.tmp", path)
    path
  end

  def request(url)
    raise Error, "Unexpected Hansard URL: #{url}" unless url.start_with?(SITE)

    if @offline
      path = File.expand_path(URI(url).path.delete_prefix(URI(SITE).path), @offline)
      raise Error, "Outside saved site: #{url}" unless path.start_with?("#{File.expand_path(@offline)}/")

      return File.binread(path)
    end

    sleep @delay if @delay.positive?
    uri = URI(url)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 30, read_timeout: 120) do |http|
      http.request(Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT))
    end
    raise Error, "#{url} returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response.body
  end
end

FetchAct.run_cli { |config| FetchAct.new(**FetchAct.parse_args(ARGV, config: config)).run } if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
