# frozen_string_literal: true

require "digest"
require_relative "../lib/wa_hansard_fetcher"
require_relative "../lib/wa_pdf_day"

# Prefer daily XML. When XML is missing, the calendar can instead
# point to a complete sitting-day PDF. Never use a subject extract as a day.
class WaStateListings < WaHansardFetcher
  # Recheck receipts from before trailing scanned pages were preserved.
  PDF_VERSION = "pdf-v2"
  XML_START = Date.new(2021, 4, 1)
  FIRST = { "lh" => Date.new(1890, 12, 30), "uh" => Date.new(1870) }.freeze

  def offer_year(plan, year)
    days = sittings(year)
    if days.empty? && year < Date.today.year
      raise Error, "Empty WA calendar for #{year}" if year >= XML_START.year

      @logger.warn "No WA calendar entries for #{year}, check the PDF archive"
    end

    # Prefer XML if the calendar lists both formats separately for a sitting.
    days.sort_by { |_, event| event["hasXml"] ? 0 : 1 }.each do |date, event|
      code = event.fetch("houseCode")
      raise Error, "Unexpected date #{date} in #{year}" if date.year != year || date < FIRST.fetch(code)

      event = self.class.daily_event(date, event)
      next unless event
      next unless event["hasXml"] || event["hasPdf"]
      next unless calendar_days(plan).add?([date, code])

      folder = HOUSE_DIRECTORIES.fetch(code)
      if event["hasXml"]
        plan.offer(date, folder, event) { fetch_chamber_day(date, event) }
      else
        next if offer_saved_xml?(plan, date, event)

        plan.offer(date, folder, [PDF_VERSION, event]) { download_pdf(date, event) }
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

      raise Error, "Outside the WA PDF period: #{path}" unless date >= FIRST.fetch(code)
      raise Error, "Duplicate WA day: #{path}" if days.key?([date, code])

      days[[date, code]] = path
    end
    raise Error, "No YYYYMMDD_Assembly.pdf or YYYYMMDD_Council.pdf in #{archive}" if days.empty?

    days.each do |(date, code), path|
      next if calendar_days(plan).include?([date, code])

      event = { "sittingDate" => date.to_s, "houseCode" => code, "houseName" => WaPdfDay::HOUSE.fetch(code), "hasPdf" => true }
      next if offer_saved_xml?(plan, date, event)

      plan.offer(date, HOUSE_DIRECTORIES.fetch(code), [PDF_VERSION, Digest::SHA256.file(path).hexdigest]) do
        save_pdf(date, event, File.binread(path))
      end
    end
  end

  private

  # Reuse the original calendar entry and receipt to repair a database gap
  # offline without replacing Parliament's XML with a converted PDF.
  def offer_saved_xml?(plan, date, event)
    folder = HOUSE_DIRECTORIES.fetch(event.fetch("houseCode"))
    directory = File.join(@orig_dir, folder, date.to_s)
    saved = File.exist?(directory) ? directory : backup_path(directory)
    return false unless published_xml?(saved, date, event)

    metadata = JSON.parse(File.read(File.join(saved, "event.json")))
    plan.offer(date, folder, metadata) do
      restore_day(directory)
      raise Error, "Saved XML changed for #{date}" unless published_xml?(directory, date, event)
    end
    true
  end

  # Remember live sources even when a matching receipt means no download is queued.
  # The archive supplements only the gaps in this scan.
  def calendar_days(plan)
    unless @plan.equal?(plan)
      @plan = plan
      @calendar_days = Set.new
    end
    @calendar_days
  end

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
    directory = File.join(@orig_dir, HOUSE_DIRECTORIES.fetch(code), date.to_s)
    restore_day(directory)
    raise Error, "Refusing to replace published XML with PDF" if published_xml?(directory, date, event)

    xml = WaPdfDay.new(date, code).extract(bytes)
    check_day(xml, date, event)
    save_day(directory, event.merge("sourceFormat" => "pdf"), xml, bytes)
  end
end
