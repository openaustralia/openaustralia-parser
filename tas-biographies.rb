#!/usr/bin/env ruby
# frozen_string_literal: true

require "base64"
require "csv"
require "date"
require "digest"
require "fileutils"
require "json"
require "nokogiri"
require "optparse"
require "rmagick"
require "tempfile"
require "uri"

class TasBiographies
  SITE = "www.parliament.tas.gov.au"
  INDEX = "/visit-and-learn/historyindex/members/"
  SIZES = { "mps" => [44, 59], "mpsL" => [88, 118], "mpsXL" => [150, 200] }.freeze
  COLUMNS = ["dob", "date of death", "positions held", "source"].freeze

  def self.parse_args(args)
    options = { cache: File.join(__dir__, "tmp/tas-members"), data: File.join(__dir__, "data") }
    OptionParser.new do |opts|
      opts.banner = "Usage: ruby tas-biographies.rb --input=EXPORT --output-dir=DIR [options]"
      opts.on("--input=PATH", "Browser export in JSON Lines format") { |v| options[:input] = v }
      opts.on("--output-dir=PATH", "Stage photos and review.csv in DIR") { |v| options[:output] = v }
      opts.on("--cache-dir=PATH", "Cache downloaded pages (default tmp/tas-members)") { |v| options[:cache] = v }
      opts.on("--data-dir=PATH", "Data directory (default data)") { |v| options[:data] = v }
      opts.on("--cache-only", "Import pages without changing the CSV or staging photos") { options[:cache_only] = true }
      opts.on("--ids=IDS", "Only process these comma-separated Tasmania IDs") do |value|
        ids = value.split(",")
        raise ArgumentError, "Invalid Tasmania IDs: #{value}" if ids.empty? || ids.any? { |id| !id.match?(/\A[1-9]\d*\z/) }

        options[:ids] = ids.uniq
      end
    end.parse!(args)
    raise ArgumentError, "Specify --output-dir, or --cache-only with --input, and no positional arguments" unless
      args.empty? && (options[:cache_only] ? options[:input] : options[:output])

    options
  end

  def initialize(cache:, data:, output: nil, input: nil, cache_only: false, ids: nil)
    @cache = cache
    @data = data
    @output = output
    @input = input
    @cache_only = cache_only
    @ids = ids
  end

  def run
    import if @input
    return if @cache_only

    people_path = File.join(@data, "tas/people.csv")
    people = CSV.read(people_path, headers: true)
    COLUMNS.each { |column| people.each { |row| row[column] = nil unless row.headers.include?(column) } }
    names = people.group_by { |row| normalize(row["last name"]) }
    indexes = cached("index").flat_map { |record| index_entries(record) }
                             .group_by { |entry| normalize(entry[:name].split(",", 2).first) }
    raise ArgumentError, "No member index entries in #{@cache}" if indexes.empty?

    if @ids
      unknown = @ids - people.map { |row| row["tas id"] }
      raise ArgumentError, "Unknown Tasmania IDs: #{unknown.join(', ')}" unless unknown.empty?
    end
    links = CSV.read(File.join(@data, "person-links.csv"), headers: true)
               .select { |row| row["state"] == "TAS" }
               .to_h { |row| [row["state id"], row["person id"]] }
    review = []
    updated = 0
    photos = 0

    people.each do |row|
      next if @ids && !@ids.include?(row["tas id"])

      key = normalize("#{row['last name']}, #{row['first name']}")
      surname = normalize(row["last name"])
      candidates = indexes.fetch(surname, []).select do |entry|
        compatible_given?(row["first name"], entry[:name].split(",", 2).last)
      end
      owners = if candidates.size == 1
                 names.fetch(surname).count do |person|
                   compatible_given?(person["first name"], candidates.first[:name].split(",", 2).last)
                 end
               end
      if candidates.size != 1 || owners != 1
        review << [row["tas id"], key, "", "name is missing or ambiguous in the index"]
        next
      end
      entry = candidates.first
      profile_path = File.join(@cache, "profile", "#{Digest::SHA256.hexdigest(entry[:url])}.json")
      record = JSON.parse(File.read(profile_path)) if File.exist?(profile_path)
      unless record
        review << [row["tas id"], key, entry[:url], "biography is not cached"]
        next
      end
      fields, photo = biography(record)
      surname = normalize(fields.fetch("Surname", []).first)
      given = normalize(fields.fetch("Given Names", []).first)
      index_given = entry[:name].split(",", 2).last
      unless surname == normalize(row["last name"]) && compatible_given?(given, row["first name"]) &&
             compatible_given?(given, index_given)
        review << [row["tas id"], key, entry[:url], "biography name differs from index"]
        next
      end
      begin
        values = {
          "dob" => date(fields.fetch("Date and Place of Birth", []).first),
          "date of death" => date(fields.fetch("Date of Death", []).first),
          "positions held" => fields.fetch("Positions Held", []).reject(&:empty?).uniq.join(" | "),
          "source" => entry[:url]
        }
      rescue Date::Error => e
        review << [row["tas id"], key, entry[:url], "invalid date: #{e.message}"]
        next
      end
      { "Date and Place of Birth" => "dob", "Date of Death" => "date of death" }.each do |label, column|
        raw = fields.fetch(label, []).first.to_s
        review << [row["tas id"], key, entry[:url], "unparsed #{label}: #{raw}"] if !raw.empty? && values[column].nil?
      end
      conflicts = values.keys.select { |column| !row[column].to_s.empty? && !values[column].to_s.empty? && row[column] != values[column] }
      unless conflicts.empty?
        review << [row["tas id"], key, entry[:url], "conflicting #{conflicts.join(', ')}"]
        next
      end
      values.each { |column, value| row[column] = value if row[column].to_s.empty? && !value.to_s.empty? }
      updated += 1
      review << [row["tas id"], key, entry[:url], "photo download incomplete"] if record["photo_pending"]
      linked = links[row["tas id"]]
      person_id = linked || (9_000_000 + Integer(row["tas id"], 10)).to_s
      photos += 1 if photo && write_photo(person_id, photo, linked: !linked.nil?)
    end
    FileUtils.mkdir_p(@output)
    CSV.open(File.join(@output, "review.csv"), "w") do |csv|
      csv << ["tas id", "name", "url", "reason"]
      review.each { |row| csv << row }
    end
    Tempfile.create(["people-", ".csv"], File.dirname(people_path)) do |file|
      file.chmod(File.stat(people_path).mode & 0o777)
      csv = CSV.new(file)
      csv << people.headers
      people.each do |row|
        values = people.headers.map { |header| row[header] }
        values.pop while values.length > 4 && values.last.to_s.empty?
        csv << values
      end
      file.flush
      File.rename(file.path, people_path)
    end
    puts "Matched #{updated} people, staged #{photos} photos; #{review.size} need review"
  end

  private

  def normalize(text)
    text.to_s.downcase.gsub(/[[:space:]]+/, " ").strip
  end

  def compatible_given?(first, second)
    a = normalize(first)
    b = normalize(second)
    !a.empty? && !b.empty? && (a == b || a.start_with?("#{b} ") || b.start_with?("#{a} "))
  end

  def valid_url!(url, path)
    uri = URI.parse(url)
    raise ArgumentError, "Unexpected URL: #{url}" unless uri.scheme == "https" && uri.host == SITE && uri.path.start_with?(path) && !uri.userinfo
  end

  def import
    File.foreach(@input, chomp: true) do |line|
      record = JSON.parse(line)
      type = record.fetch("type")
      raise ArgumentError, "Unexpected record type #{type}" unless %w[index profile].include?(type)

      url = record.fetch("url")
      valid_url!(url, INDEX)
      raise ArgumentError, "Missing HTML for #{url}" unless record.fetch("html").is_a?(String)

      valid_url!(record["photo"].fetch("url"), "/__data/assets/image/") if record["photo"]
      directory = File.join(@cache, type)
      FileUtils.mkdir_p(directory)
      path = File.join(directory, "#{Digest::SHA256.hexdigest(url)}.json")
      File.write("#{path}.tmp", JSON.generate(record))
      File.rename("#{path}.tmp", path)
    end
  end

  def cached(type)
    Dir.glob(File.join(@cache, type, "*.json")).map { |file| JSON.parse(File.read(file)) }
  end

  def index_entries(record)
    Nokogiri::HTML(record.fetch("html")).css('main a[href*="/historyindex/members/"]').filter_map do |link|
      name = link.text.strip
      next unless name.include?(",")

      url = URI.join(record.fetch("url"), link["href"]).to_s
      valid_url!(url, INDEX)
      { name: name, url: url }
    end.uniq
  end

  def biography(record)
    fields = Hash.new { |hash, key| hash[key] = [] }
    doc = Nokogiri::HTML(record.fetch("html"))
    doc.css("main p strong").each do |label|
      key = label.text.tr("\u00a0", " ").strip.delete_suffix(":").strip
      text = label.parent.text.tr("\u00a0", " ").sub(label.text.tr("\u00a0", " "), "").split.join(" ")
      fields[key] << text
    end
    [fields, record["photo"]]
  end

  def date(value)
    match = value.to_s.match(/\A(\d{1,2} [A-Za-z]+ \d{4})(?=\z|[\s,–—-])/)
    Date.strptime(match[1], "%d %B %Y").iso8601 if match
  rescue Date::Error
    raise Date::Error, value
  end

  def write_photo(person_id, photo, linked:)
    raise ArgumentError, "Invalid person id #{person_id}" unless person_id.match?(/\A\d+\z/)
    return false if linked && Dir.glob(File.join(@output, "mps", "#{person_id}.{jpg,jpeg,png}")).any?

    files = SIZES.to_h { |size, dimensions| [File.join(@output, size, "#{person_id}.jpg"), dimensions] }
    return false if files.keys.all? { |file| File.exist?(file) }

    data = photo.fetch("data")
    prefix = %r{\Adata:image/(?:jpeg|png|gif|webp);base64,}i
    raise ArgumentError, "Unexpected image data for #{person_id}" unless data.match?(prefix)

    image = Magick::Image.from_blob(Base64.strict_decode64(data.sub(prefix, ""))).first
    raise ArgumentError, "Unexpected image format #{image.format}" unless %w[JPEG PNG GIF WEBP].include?(image.format)

    files.each do |file, (width, height)|
      next if File.exist?(file)

      FileUtils.mkdir_p(File.dirname(file))
      image.resize_to_fill(width, height).write("#{file}.tmp") { |info| info.format = "JPEG" }
      File.rename("#{file}.tmp", file)
    end
    true
  ensure
    image&.destroy!
  end
end

TasBiographies.new(**TasBiographies.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
