# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

# Answers GET requests over one kept-open HTTPS connection, as a new connection for every request is slow. It has the
# same get(url) and close as SaChromeClient, so StateHansardFetcher can use either.
class HansardHttpClient
  # Raised when there is no answer at all, which a later try can get past. SaChromeClient::Error is one too.
  class Error < StandardError; end

  USER_AGENT = "OpenAustralia.org.au Hansard parser (https://github.com/openaustralia/openaustralia-parser)"

  NETWORK_ERRORS = [
    Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNRESET, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError, IOError
  ].freeze

  # Returns the status and the body, as UTF-8.
  def get(url)
    uri = URI(url)
    response = connection(uri).request(Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT))
    [response.code.to_i, String.new(response.body.to_s, encoding: Encoding::UTF_8)]
  rescue *NETWORK_ERRORS => e
    close
    raise Error, "#{url}: #{e.message}"
  end

  def close
    @connection&.finish if @connection&.started?
  rescue IOError
    nil
  ensure
    @connection = nil
  end

  private

  def connection(uri)
    close if @connection && @connection.address != uri.host
    @connection ||= Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 30)
  end
end
