# frozen_string_literal: true

require_relative "../lib/wa_hansard_fetcher"

# The WA calendar also includes PDF-only days. The WA loader needs daily XML.
class WaStateListings < WaHansardFetcher
  def offer_year(plan, year)
    sittings(year).each do |date, event|
      next unless event["hasXml"]

      plan.offer(date, HOUSE_DIRECTORIES.fetch(event["houseCode"]), event) { fetch_chamber_day(date, event) }
    end
  end
end
