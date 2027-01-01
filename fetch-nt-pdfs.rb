#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"

require "date"
require "digest"
require "fileutils"
require "json"
require "net/http"
require "optparse"
require "tempfile"
require "uri"

require_relative "lib/configuration"

# Downloads Territory Stories PDFs with their original records and attribution information into <xml_path>/orig/nt_pdfs.
class FetchNtPdfs
  class Error < StandardError; end

  SITE = "https://territorystories.nt.gov.au"
  STORAGE = "https://ntdl-territorystories.s3.amazonaws.com/"
  COLLECTION = "15th assembly 2024 -"
  LICENCE = "https://creativecommons.org/licenses/by/4.0/"
  USER_AGENT = "OpenAustralia.org.au (https://github.com/openaustralia/openaustralia-parser)"

  def self.parse_args(args, config: nil)
    options = { collection: COLLECTION, delay: 0.5 }
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: fetch-nt-pdfs.rb [options]"
      opts.on("--output-dir=PATH", "Save into PATH/orig/nt_pdfs instead of conf.xml_path/orig/nt_pdfs") do |path|
        options[:output_dir] = path
      end
      opts.on("--collection=NAME", "Territory Stories collection (default 15th assembly 2024 -)") do |name|
        options[:collection] = name
      end
      opts.on("--delay=SECONDS", Float, "Delay between requests (default 0.5)") { |seconds| options[:delay] = seconds }
    end
    begin
      parser.parse!(args)
    rescue OptionParser::ParseError => e
      abort "#{e.class}: #{e.message}"
    end
    abort parser.banner unless args.empty?
    abort "Delay must be non-negative" if options[:delay].negative?
    root = options[:output_dir] || (config || Configuration.new).xml_path
    options.merge(output_dir: File.join(root, "orig", "nt_pdfs"))
  end

  def initialize(output_dir:, collection: COLLECTION, delay: 0.5)
    @output_dir = output_dir
    @collection = collection
    @delay = delay
  end

  def run
    fetch
  rescue Error, JSON::ParserError, IndexError, TypeError, Date::Error,
         Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError => e
    abort "#{e.class}: #{e.message}"
  end

  def fetch
    FileUtils.mkdir_p(@output_dir)
    listing = json(request("#{SITE}/api/search", { search: { collection: [@collection] }, limit: false }))
    entries = listing.fetch("results")
    raise Error, "The collection listing is empty or incomplete" unless entries.is_a?(Array) && entries.size == listing.fetch("total") && entries.any?

    handles = entries.map { |entry| entry.fetch("handle") }
    raise Error, "The collection listing contains duplicate handles" unless handles.uniq.size == handles.size

    save("collection.json", "#{JSON.pretty_generate(listing)}\n")
    save("LICENSE-CC-BY-4.0.txt", request("#{LICENCE}legalcode.txt"))
    manifest = entries.map do |entry|
      raise Error, "No PDF for #{entry.fetch('handle')}" unless entry["haspdfdocument"]

      fetch_record(entry)
    end
    save("manifest.json", "#{JSON.pretty_generate(manifest)}\n")
    puts "Saved #{manifest.size} PDFs with metadata and citations in #{@output_dir}"
    manifest
  end

  private

  def fetch_record(entry)
    handle = entry.fetch("handle")
    match = %r{\Ahttps://hdl\.handle\.net/10070/(\d+)\z}.match(handle)
    raise Error, "Unexpected handle: #{handle}" unless match

    id = match[1]
    query = URI.encode_www_form(handle: "10070/#{id}")
    record = json(request("#{SITE}/api/full_record?#{query}")).fetch("results").fetch(0)
    raise Error, "Record handle mismatch: #{handle}" unless record.fetch("handle") == handle

    metadata = JSON.parse(record.fetch("metadata"))
    licence = licence(metadata, handle)
    citation = citation(record, metadata)

    path = record.fetch("pdfpath")
    raise Error, "Missing PDF path for #{handle}" unless path.is_a?(String) && path.start_with?("ts/")

    url = STORAGE + path.split("/").map { |part| URI.encode_www_form_component(part).gsub("+", "%20") }.join("/")
    pdf_name = "#{id}.pdf"
    record_name = "#{id}.json"
    saved_record = File.join(@output_dir, record_name)
    pdf_file = File.join(@output_dir, pdf_name)
    previous = JSON.parse(File.read(saved_record)) if File.exist?(saved_record)
    unchanged = previous && %w[modified bitstreamuuid pdfpath].all? { |key| previous[key] == record[key] }
    if unchanged && File.exist?(pdf_file) && File.binread(pdf_file, 5) == "%PDF-"
      puts "Already saved: #{id} #{record.fetch('title')}"
    else
      pdf = request(url)
      raise Error, "Not a PDF: #{url}" unless pdf.start_with?("%PDF-")

      save(pdf_name, pdf)
      puts "Downloaded: #{id} #{record.fetch('title')}"
    end

    save("#{id}.citation.txt", citation)
    save(record_name, "#{JSON.pretty_generate(record)}\n")
    { filename: pdf_name, title: record.fetch("title"), handle: handle, download_url: url,
      licence: licence, copyright_owner: metadata.fetch("Copyright owner"),
      citation_file: "#{id}.citation.txt", metadata_file: record_name, sha256: Digest::SHA256.file(pdf_file).hexdigest }
  end

  def citation(record, metadata)
    date = metadata.fetch("Date").fetch(0)
    year = date.match?(/\A\d{4}\z/) ? Integer(date) : Date.iso8601(date).year
    collection = metadata.fetch("Collection").fetch(0)
    <<~TEXT
      Library & Archives NT. (#{year}). #{record.fetch('title')}. #{collection} Collection. #{record.fetch('handle')}.

      Citation generated using the Territory Stories acknowledgement format.
      Copyright owner: #{metadata.fetch('Copyright owner').join('; ')}
      Licence: #{metadata.fetch('Use').join('; ')}
      Licence URL: #{licence(metadata, record.fetch('handle'))}
      Licence URL source: #{metadata.key?('License') ? 'original record' : "canonical URL for the record's explicit CC BY 4.0 label"}
      Source: #{SITE}/#{record.fetch('handle').delete_prefix('https://hdl.handle.net/')}
      Original PDF downloaded without alteration. Indicate changes when publishing adapted material.
      Keep this attribution and the licence link with any published extract or parsed version.
      See the original record JSON and LICENSE-CC-BY-4.0.txt for the source metadata and licence terms.
      Territory Stories notes that its generated acknowledgements may need modification.
      Check the source site's copyright, moral rights and cultural protocols before publication:
      https://lant.nt.gov.au/copyright-and-northern-territory-library-content
    TEXT
  end

  def licence(metadata, handle)
    urls = metadata["License"]
    return LICENCE if urls == [LICENCE]
    return LICENCE if urls.nil? && metadata["Use"] == ["Attribution International 4.0 (CC BY 4.0)"]

    raise Error, "Review the licence for #{handle}: #{urls.inspect}, #{metadata['Use'].inspect}"
  end

  def request(url, body = nil)
    sleep @delay if @delay.positive?
    uri = URI(url)
    request = if body
                Net::HTTP::Post.new(uri, "Content-Type" => "application/json").tap { |post| post.body = JSON.generate(body) }
              else
                Net::HTTP::Get.new(uri)
              end
    request["User-Agent"] = USER_AGENT
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 30, read_timeout: 120) do |http|
      http.request(request)
    end
    raise Error, "#{url} returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response.body
  end

  def json(body)
    result = JSON.parse(body)
    raise Error, "Territory Stories reported an unsuccessful request" unless result.fetch("success") == true

    result
  end

  def save(name, content)
    Tempfile.create([".nt-download-", ".tmp"], @output_dir) do |file|
      file.binmode
      file.write(content)
      # Tempfile makes files only their owner can read, and Apache serves these.
      file.chmod(0o644)
      file.close
      File.rename(file.path, File.join(@output_dir, name))
    end
  end
end

FetchNtPdfs.new(**FetchNtPdfs.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
