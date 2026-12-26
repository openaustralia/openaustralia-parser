# frozen_string_literal: true

require "ferrum"

require_relative "hansard_http_client"

# Answers GET requests through a headless Chrome. The Parliament of South Australia's firewall answers its Hansard API
# with a JavaScript check, which a plain HTTP client can't pass.
#
# BROWSER_PATH names the Chrome or Chromium to run, when it isn't where Ferrum looks.
class SaChromeClient
  # A HansardHttpClient::Error, so StateHansardFetcher tries again as it does after a dropped connection.
  class Error < HansardHttpClient::Error; end

  # The firewall's check page says this in its description.
  CHALLENGE_MARKER = "Azure WAF"

  # How long to wait for the check to finish and the page to load in its place.
  CHALLENGE_WAIT = 20

  def initialize(browser_path: ENV.fetch("BROWSER_PATH", nil), sleeper: Kernel.method(:sleep))
    @browser_path = browser_path
    @sleeper = sleeper
  end

  # Returns the status and the body exactly as the server sent it.
  def get(url)
    browser.go_to(url)
    CHALLENGE_WAIT.times do
      response = browser.network.response
      raise Error, "#{url} gave no response" unless response

      body = response.body.to_s
      return [response.status, body.dup.force_encoding(Encoding::UTF_8)] unless body.include?(CHALLENGE_MARKER)

      @sleeper.call(1)
    end
    raise Error, "#{url} is still behind the firewall's check after #{CHALLENGE_WAIT} seconds"
  rescue Ferrum::Error => e
    close
    raise Error, "#{url}: #{e.message}"
  end

  def close
    # Not quit: AppArmor refuses its kill signal when a snap Chromium was started from VS Code.
    @browser&.shutdown
    @browser = nil
  end

  private

  def browser
    @browser ||= Ferrum::Browser.new(browser_path: @browser_path, timeout: 30)
  end
end
