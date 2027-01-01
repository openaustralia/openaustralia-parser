# frozen_string_literal: true

require_relative "../fetch-nt-pdfs"
require_relative "../lib/nt_hansard_days"

# Inspect Territory Stories metadata first. The normal downloader still handles
# licensing, attribution and the PDF when a record is selected for import.
class NtStateListings < FetchNtPdfs
  # What changes when a new version is published. The rest includes suggestions that differ on every request.
  VERSION = %w[handle modified bitstreamuuid pdfpath title].freeze

  def initialize(root)
    @root = root
    super(output_dir: File.join(root, "orig", "nt_pdfs"))
  end

  def offer_days(plan)
    listing = json(request("#{SITE}/api/search", { search: { collection: [@collection] }, limit: false }))
    entries = listing.fetch("results")
    handles = entries.map { |entry| entry.fetch("handle") }
    raise Error, "Empty or incomplete Territory Stories listing" unless entries.any? && handles.uniq.size == listing.fetch("total") && handles.uniq == handles

    entries.each do |entry|
      plan.listing(entry.fetch("handle")) { offer_record(plan, entry) }
    end
  end

  private

  def offer_record(plan, entry)
    handle = entry.fetch("handle")
    id = handle[%r{\Ahttps://hdl\.handle\.net/10070/(\d+)\z}, 1]
    raise Error, "Unexpected handle: #{handle}" unless id

    query = URI.encode_www_form(handle: "10070/#{id}")
    record = json(request("#{SITE}/api/full_record?#{query}")).fetch("results").fetch(0)
    raise Error, "Record handle mismatch" unless record.fetch("handle") == handle

    title = record.fetch("title")
    return unless title.start_with?(NtHansardDays::FINAL, NtHansardDays::DRAFT)

    date = Date.iso8601(record.fetch("start_date")[0, 10])
    draft = title.start_with?(NtHansardDays::DRAFT)
    plan.offer(date, NtHansardDays::HOUSE_FOLDER, record.slice(*VERSION), draft: draft) do
      download(entry, record, date, draft)
    end
  end

  def download(entry, record, date, draft)
    FileUtils.mkdir_p(@output_dir)
    save("LICENSE-CC-BY-4.0.txt", request("#{LICENCE}legalcode.txt")) unless File.exist?(File.join(@output_dir, "LICENSE-CC-BY-4.0.txt"))
    files = fetch_record(entry)
    saved = JSON.parse(File.read(File.join(@output_dir, files.fetch(:metadata_file))))
    raise Error, "Record changed during download" unless record.slice(*VERSION) == saved.slice(*VERSION)

    day = NtHansardDays::Day.new(date: date, draft: draft, record: record, pdf: File.join(@output_dir, files.fetch(:filename)))
    writer = NtHansardDays.new(pdf_dir: @output_dir, output_dir: File.join(@root, "orig"), speakers: NtSpeakers.new("data/nt/members.csv"))
    unmatched = writer.write(day)
    warn "#{date}: unmatched speakers #{unmatched.inspect}" unless unmatched.empty?
  end
end
