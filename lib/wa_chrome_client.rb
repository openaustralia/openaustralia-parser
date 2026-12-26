# frozen_string_literal: true

require "base64"
require "ferrum"
require "json"

# Answers GET requests to the Parliament of Western Australia's website through a headless Chrome. The site's firewall
# answers anything that can't run its JavaScript check with a 403, so the browser opens a page first to pass the check,
# then asks for each address from inside that page. Asking from the page, rather than going to each address, also gets
# the daily XML, which the site sends as a download.
#
# BROWSER_PATH names the Chrome or Chromium to run, when it isn't where Ferrum looks.
class WaChromeClient
  class Error < StandardError; end
  class Unavailable < Error; end

  SITE = "https://www.parliament.wa.gov.au"

  # A light page to open first, so the browser has passed the firewall's check before it asks for anything else.
  START_PAGE = "#{SITE}/hansard/search/calendar".freeze

  # The firewall's check page says this in its title.
  CHALLENGE_MARKER = "Azure WAF"

  # How long to wait for the check to finish and the start page to load in its place.
  CHALLENGE_WAIT = 30

  # How long to wait for an answer, in seconds. A day's XML is under a megabyte.
  REQUEST_TIMEOUT = 60

  # Reads a response's bytes as base64, a block at a time, as String.fromCharCode takes only so many arguments.
  BASE64_BODY = <<~JS
    response.arrayBuffer().then(buffer => {
      const bytes = new Uint8Array(buffer);
      let text = "";
      for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      return btoa(text);
    })
  JS

  def initialize(browser_path: ENV.fetch("BROWSER_PATH", nil), sleeper: Kernel.method(:sleep))
    @browser_path = browser_path
    @sleeper = sleeper
  end

  # Returns the status and the body exactly as the server sent it. When the firewall asks for its check again, the
  # start page is opened again and the address asked for once more. Pass binary: true for an image, whose bytes
  # would not survive being read as text.
  def get(url, binary: false)
    pass_check unless @checked
    status, body = fetch(url, binary)
    if challenge?(body)
      pass_check
      status, body = fetch(url, binary)
      raise Error, "#{url} is still behind the firewall's check" if challenge?(body)
    end
    [status, body]
  rescue Ferrum::Error => e
    close
    raise Error, "#{url}: #{e.message}"
  end

  def close
    # Not quit: AppArmor refuses its kill signal when a snap Chromium was started from VS Code.
    @browser&.shutdown
    @browser = nil
    @checked = false
  end

  private

  def browser
    @browser ||= Ferrum::Browser.new(browser_path: @browser_path, timeout: REQUEST_TIMEOUT + 10)
  end

  def pass_check
    browser.go_to(START_PAGE)
    CHALLENGE_WAIT.times do
      title = browser.page.evaluate("document.title").to_s
      if !title.empty? && !title.include?(CHALLENGE_MARKER)
        @checked = true
        return
      end

      @sleeper.call(1)
    end
    raise Unavailable, "#{START_PAGE} is still behind the firewall's check after #{CHALLENGE_WAIT} seconds"
  rescue Ferrum::Error => e
    close
    raise Unavailable, "#{START_PAGE}: #{e.message}"
  end

  def fetch(url, binary)
    raise Error, "#{url} is not on #{SITE}" unless url.start_with?("#{SITE}/")

    # The page can only hand back a string, so bytes come back as base64.
    read = binary ? BASE64_BODY : "response.text()"
    answer = browser.page.evaluate(<<~JS)
      fetch(#{url.to_json}, { credentials: "same-origin", signal: AbortSignal.timeout(#{REQUEST_TIMEOUT * 1000}) })
        .then(response => #{read}.then(body => ({ status: response.status, body: body })))
    JS
    raise Error, "#{url} gave no response" unless answer.is_a?(Hash)

    body = answer["body"].to_s
    [answer["status"], binary ? Base64.strict_decode64(body) : body]
  end

  def challenge?(body)
    body.include?(CHALLENGE_MARKER)
  end
end
