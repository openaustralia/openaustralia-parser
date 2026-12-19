# frozen_string_literal: true

require "digest"
require_relative "wa_hansard_fetcher"
require_relative "wa_pdf_day"

# Prefer daily XML. When XML is missing, the calendar can instead
# point to a complete sitting-day PDF. Never use a subject extract as a day.
class WaStateListings < WaHansardFetcher
  XML_START = Date.new(2021, 4, 1)
  FIRST = { "lh" => Date.new(1890, 12, 30), "uh" => Date.new(1870) }.freeze

  def offer_year(plan, year)
    days = sittings(year)
    if days.empty? && year < Date.today.year
      raise Error, "Empty WA calendar for #{year}" if year >= XML_START.year

      @logger.warn "No WA calendar entries for #{year}, check the PDF archive"
    end

    days.each do |date, event|
      code = event.fetch("houseCode")
      raise Error, "Unexpected date #{date} in #{year}" if date.year != year || date < FIRST.fetch(code)

      folder = HOUSE_DIRECTORIES.fetch(code)
      if event["hasXml"]
        plan.offer(date, folder, event) { fetch_chamber_day(date, event) }
      elsif event["hasPdf"]
        plan.offer(date, folder, ["pdf", event]) { download_pdf(date, event) }
      end
    end
  end

  # Local full-day files can supplement incomplete calendars, or be processed
  # offline on a machine without access to Parliament. Ignore unrelated files.
  def offer_archive(plan, archive)
    paths = Dir.glob(File.join(archive, "**", "*.[pP][dD][fF]"))
    days = {}
    paths.each do |path|
      date, code = archive_key(File.basename(path))
      next unless date

      raise Error, "Outside the WA PDF period: #{path}" unless date >= FIRST.fetch(code) && date < XML_START
      raise Error, "Duplicate WA day: #{path}" if days.key?([date, code])

      days[[date, code]] = path
    end
    raise Error, "No YYYYMMDD_Assembly.pdf or YYYYMMDD_Council.pdf in #{archive}" if days.empty?

    days.each do |(date, code), path|
      event = { "sittingDate" => date.to_s, "houseCode" => code, "houseName" => WaPdfDay::HOUSE.fetch(code), "hasPdf" => true }
      plan.offer(date, HOUSE_DIRECTORIES.fetch(code), ["pdf", Digest::SHA256.file(path).hexdigest]) do
        save_pdf(date, event, File.binread(path))
      end
    end
  end

  private

  def archive_key(name)
    if (file = /\A(\d{8})_(Assembly|Council)\.pdf\z/i.match(name))
      [Date.strptime(file[1], "%Y%m%d"), file[2].casecmp?("Assembly") ? "lh" : "uh"]
    elsif (file = /\A([AC])\d+ S\d+ (\d{8}) All\.pdf\z/i.match(name))
      [Date.strptime(file[2], "%Y%m%d"), file[1].casecmp?("A") ? "lh" : "uh"]
    end
  end

  def download_pdf(date, event)
    code = event.fetch("houseCode")
    url = "#{BASE_URL}/daily/#{code}/#{date}"
    @sleeper.call(@delay) if @delay.positive?
    status, bytes = @client.get(url, binary: true)
    raise Error, "#{url} returned #{status}" unless status == 200

    save_pdf(date, event.merge("sourceUrl" => url), bytes)
  end

  def save_pdf(date, event, bytes)
    code = event.fetch("houseCode")
    xml = WaPdfDay.new(date, code).extract(bytes)
    check_day(xml, date, event)
    directory = File.join(@orig_dir, HOUSE_DIRECTORIES.fetch(code), date.to_s)
    save(File.join(directory, "day.pdf"), bytes)
    save(File.join(directory, "day.xml"), xml)
    save(File.join(directory, "event.json"), JSON.pretty_generate(event.merge("sourceFormat" => "pdf")))
  end
end
