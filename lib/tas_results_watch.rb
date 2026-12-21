# frozen_string_literal: true

require "logger"
require "net/http"
require "nokogiri"
require "uri"
require "tempfile"

# Watches the Tasmanian Electoral Commission's pages for results it hadn't published when data/tas was last updated:
# a new House of Assembly election or recount, or a new Legislative Council election or by-election. Each one means
# someone may have entered or left, so data/tas needs updating by hand. The Parliament of Tasmania's own site asks
# robots not to visit, so this is the only source checked.
class TasResultsWatch
  class Error < StandardError; end

  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"
  PAGES = %w[
    https://www.tec.tas.gov.au/house-of-assembly/index.html
    https://www.tec.tas.gov.au/legislative-council/index.html
    https://www.tec.tas.gov.au/legislative-council/LCHistory/Summary/2018-present.html
  ].freeze
  # Recount sheets, and election pages other than the general Previous_Elections index.
  RESULT = %r{recount|/[^/]*elections?[-_]\d{4}|StateElection\d{4}}i

  # known: the file listing the result pages already used in data/tas, one address a line.
  def initialize(known:, delay: 1.0, logger: Logger.new($stdout), getter: nil)
    @known = known
    @delay = delay
    @logger = logger
    @getter = getter || method(:get)
  end

  # The result pages the Commission links to that the known file doesn't list, in the order first found.
  def new_results
    results - known_results
  end

  # Adds every result page found to the known file, once data/tas has been updated from them.
  def remember
    content = (known_results | results).sort
    Tempfile.create("tec-results", File.dirname(@known)) do |file|
      file.puts(content)
      file.chmod(File.stat(@known).mode & 0o777) if File.file?(@known)
      file.close
      File.rename(file.path, @known)
    end
  end

  def results
    @results ||= PAGES.flat_map do |page|
      found = links(page, @getter.call(page))
      raise Error, "No result links found on #{page}" if found.empty?

      found
    end.uniq
  end

  private

  def known_results
    File.exist?(@known) ? File.readlines(@known, chomp: true).reject(&:empty?) : []
  end

  def links(page, html)
    Nokogiri::HTML(html, nil, "UTF-8").css("a[href]").filter_map do |a|
      href = a["href"].strip
      next if href.empty? || href.start_with?("#", "mailto:")

      url = URI.join(page, href.gsub(" ", "%20")).tap { |u| u.query = u.fragment = nil }
      url.to_s if url.host == "www.tec.tas.gov.au" && url.path.match?(RESULT)
    rescue URI::Error
      nil
    end
  end

  def get(url)
    sleep(@delay) if @delay.positive?
    uri = URI(url)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 60) do |http|
      http.request(Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT))
    end
    raise Error, "#{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    String.new(response.body, encoding: Encoding::UTF_8)
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, IOError => e
    raise Error, "#{uri}: #{e.message}"
  end
end
