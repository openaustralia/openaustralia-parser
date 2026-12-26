#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

require "optparse"

require_relative "lib/nt_hansard_days"

# Turns the Northern Territory Hansard PDFs that fetch-nt-pdfs.rb saved into one folder per sitting day under
# tmp/pwdata/orig/nt_legislative_assembly_debates/, for twfy's hansard:load-nt. Needs pdftohtml (poppler-utils).
class ParseNt
  def initialize(args)
    @args = args
  end

  def run
    options = { output: "tmp/pwdata/orig", members: "data/nt/members.csv" }
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: parse-nt.rb [--output-dir=PATH] [--members=CSV] [--from=DATE] [--to=DATE] <pdf-dir>"
      opts.on("--output-dir=PATH", "Write the day folders under PATH (default tmp/pwdata/orig)") { |path| options[:output] = path }
      opts.on("--members=CSV", "The members file to match speakers against (default data/nt/members.csv)") { |path| options[:members] = path }
      opts.on("--from=DATE", "Only days on or after DATE (YYYY-MM-DD)") { |date| options[:from] = Date.iso8601(date) }
      opts.on("--to=DATE", "Only days on or before DATE (YYYY-MM-DD)") { |date| options[:to] = Date.iso8601(date) }
    end
    pdf_dir = parser.parse(@args).first
    abort parser.banner unless pdf_dir

    days = NtHansardDays.new(pdf_dir: pdf_dir, output_dir: options[:output], speakers: NtSpeakers.new(options[:members]))
    failed = 0
    selected(days.days, options).each do |day|
      unmatched = days.write(day)
      next puts "#{day.date} draft: kept the final day already saved" if unmatched.nil?

      note = unmatched.empty? ? "" : " (not matched: #{unmatched.map { |name, n| "#{name} #{n}" }.join(', ')})"
      puts "#{day.date}#{' draft' if day.draft}#{note}"
    rescue NtHansardDays::Error, NtHansardParser::Error => e
      failed += 1
      warn "#{day.date}: #{e.message}"
    end
    exit 1 if failed.positive?
  end

  private

  def selected(days, options)
    days.select { |day| (options[:from].nil? || day.date >= options[:from]) && (options[:to].nil? || day.date <= options[:to]) }
  end
end

ParseNt.new(ARGV).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
