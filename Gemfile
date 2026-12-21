# frozen_string_literal: true

source "https://rubygems.org"

ruby file: ".ruby-version"

gem "activerecord", "~> 8.0.4", require: "active_record" # For sitemap generation
gem "builder", "~> 3.0"
gem "csv"
gem "ferrum", "~> 1.0" # Drives Chrome for the South Australian Hansard API
gem "htmlentities"
gem "log4r"
gem "logger"
gem "mechanize"
gem "mysql2"
gem "nokogiri", ">= 1.19.1"
gem "ostruct"
gem "rake"
gem "rmagick"
gem "ruby-progressbar"
gem "rubyzip", "~> 3.0" # Reads the Northern Territory members spreadsheet
# Pinned to the current major, matching the other OAF repos (see
# wiki page operations/monitoring in the infrastructure repo) - majors move defaults
# around, so take them deliberately.
gem "sentry-ruby", "~> 7.0"

group :development do
  gem "bundle-audit", require: false
  gem "rubocop", require: false
  gem "rubocop-rake"
  gem "rubocop-rspec"
  gem "ruby_audit", require: false
end

group :test do
  gem "rspec"
  gem "simplecov"
  gem "timecop"
  gem "vcr"
  gem "webmock"
end
