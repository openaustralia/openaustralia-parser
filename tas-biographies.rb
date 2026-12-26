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
  CURRENT_INDEX = "/house-of-assembly/currentmembers"
  CURRENT_PROFILE = "#{CURRENT_INDEX}/".freeze
  SIZES = { "mps" => [44, 59], "mpsL" => [88, 118], "mpsXL" => [150, 200] }.freeze
  COLUMNS = ["dob", "date of death", "positions held", "source"].freeze

  def self.run(args)
    options = parse_args(args)
    importer = options.delete(:current) ? CurrentPhotos : self
    importer.new(**options).run
  end

  def self.parse_args(args)
    options = { cache: File.join(__dir__, "tmp/tas-members"), data: File.join(__dir__, "data") }
    OptionParser.new do |opts|
      opts.banner = "Usage: ruby tas-biographies.rb --input=EXPORT --output-dir=DIR [options]"
      opts.on("--input=PATH", "Browser export in JSON Lines format") { |v| options[:input] = v }
      opts.on("--output-dir=PATH", "Stage photos and review.csv in DIR") { |v| options[:output] = v }
      opts.on("--cache-dir=PATH", "Cache downloaded pages (default tmp/tas-members)") { |v| options[:cache] = v }
      opts.on("--data-dir=PATH", "Data directory (default data)") { |v| options[:data] = v }
      opts.on("--cache-only", "Import pages without changing the CSV or staging photos") { options[:cache_only] = true }
      opts.on("--current-photos", "Stage current Assembly members' colour portraits") { options[:current] = true }
      opts.on("--replace-photos", "Replace existing staged photos (current portraits only)") { options[:replace_photos] = true }
      opts.on("--ids=IDS", "Only process these comma-separated Tasmania IDs") do |value|
        ids = value.split(",")
        raise ArgumentError, "Invalid Tasmania IDs: #{value}" if ids.empty? || ids.any? { |id| !id.match?(/\A[1-9]\d*\z/) }

        options[:ids] = ids.uniq
      end
    end.parse!(args)
    raise ArgumentError, "Specify --output-dir, or --cache-only with --input, and no positional arguments" unless
      args.empty? && (options[:cache_only] ? options[:input] : options[:output])
    raise ArgumentError, "--replace-photos requires --current-photos and --output-dir" if
      options[:replace_photos] && (!options[:current] || options[:cache_only])

    options
  end

  def initialize(cache:, data:, output: nil, input: nil, cache_only: false, ids: nil, replace_photos: false)
    @cache = cache
    @data = data
    @output = output
    @input = input
    @cache_only = cache_only
    @ids = ids
    @replace_photos = replace_photos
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
      url = record.fetch("url")
      case type
      when "index", "profile"
        valid_url!(url, INDEX)
      when "current-index"
        valid_url!(url, CURRENT_INDEX)
        raise ArgumentError, "Unexpected URL: #{url}" unless url == "https://#{SITE}#{CURRENT_INDEX}"
      when "current-profile"
        valid_url!(url, CURRENT_PROFILE)
      else
        raise ArgumentError, "Unexpected record type #{type}"
      end
      raise ArgumentError, "Missing HTML for #{url}" unless record.fetch("html").is_a?(String)

      valid_url!(record["photo"].fetch("url"), "/__data/assets/image/") if record["photo"]
      directory = File.join(@cache, type)
      FileUtils.mkdir_p(directory)
      path = File.join(directory, "#{Digest::SHA256.hexdigest(url)}.json")
      # An interrupted download never replaces a saved photo.
      next if record["photo_pending"] && File.exist?(path) && JSON.parse(File.read(path))["photo"]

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

  def write_photo(person_id, photo, linked:, colour: false)
    raise ArgumentError, "Invalid person id #{person_id}" unless person_id.match?(/\A\d+\z/)
    return false if colour && !@replace_photos &&
                    SIZES.keys.any? { |size| Dir.glob(File.join(@output, size, "#{person_id}.{jpg,jpeg,png}")).any? }
    return false if !@replace_photos && linked && Dir.glob(File.join(@output, "mps", "#{person_id}.{jpg,jpeg,png}")).any?

    files = SIZES.to_h { |size, dimensions| [File.join(@output, size, "#{person_id}.jpg"), dimensions] }
    return false if !@replace_photos && files.keys.all? { |file| File.exist?(file) }
    raise ArgumentError, "Alternate photo format exists for #{person_id} in #{@output}; review it before replacing" if @replace_photos && SIZES.keys.any? { |size| Dir.glob(File.join(@output, size, "#{person_id}.{jpeg,png}")).any? }

    data = photo.fetch("data")
    prefix = %r{\Adata:image/(?:jpeg|png|gif|webp);base64,}i
    raise ArgumentError, "Unexpected image data for #{person_id}" unless data.match?(prefix)

    image = Magick::Image.from_blob(Base64.strict_decode64(data.sub(prefix, ""))).first
    raise ArgumentError, "Unexpected image format #{image.format}" unless %w[JPEG PNG GIF WEBP].include?(image.format)

    if colour
      image.background_color = "white"
      image.alpha(Magick::RemoveAlphaChannel)
    end

    files.each do |file, (width, height)|
      next if !@replace_photos && File.exist?(file)

      FileUtils.mkdir_p(File.dirname(file))
      resized = image.resize_to_fill(width, height)
      resized.strip! if colour
      resized.write("#{file}.tmp") { |info| info.format = "JPEG" }
      resized.destroy!
      File.rename("#{file}.tmp", file)
    end
    true
  ensure
    image&.destroy!
  end

  class CurrentPhotos < TasBiographies
    def run
      import if @input
      return if @cache_only

      members = CSV.read(File.join(@data, "tas/members.csv"), headers: true).select do |row|
        row["chamber"] == "House of Assembly" && row["date ceased to be a member"].to_s.empty?
      end
      if @ids
        unknown = @ids - members.map { |row| row["tas id"] }
        raise ArgumentError, "Not current Assembly Tasmania IDs: #{unknown.join(', ')}" unless unknown.empty?
      end
      entries = cached("current-index").flat_map { |record| current_entries(record) }
      raise ArgumentError, "No current member index entries in #{@cache}" if entries.empty?

      links = CSV.read(File.join(@data, "person-links.csv"), headers: true)
                 .select { |row| row["state"] == "TAS" }
                 .to_h { |row| [row["state id"], row["person id"]] }
      person_ids = members.map { |member| links[member["tas id"]] || (9_000_000 + Integer(member["tas id"], 10)).to_s }
      raise ArgumentError, "Current Assembly members have duplicate person IDs" unless person_ids.uniq.size == person_ids.size

      review = []
      manifest = []
      members.each do |member|
        next if @ids && !@ids.include?(member["tas id"])

        name = current_name(member["name"])
        matches = entries.select { |entry| current_name(entry[:name]) == name }
        owners = members.count { |row| current_name(row["name"]) == name }
        if matches.size != 1 || owners != 1
          review << [member["tas id"], member["name"], "", "name is missing or ambiguous in the current index"]
          next
        end
        entry = matches.first
        profile_path = File.join(@cache, "current-profile", "#{Digest::SHA256.hexdigest(entry[:url])}.json")
        unless File.exist?(profile_path)
          review << [member["tas id"], member["name"], entry[:url], "current profile is not cached"]
          next
        end
        profile = JSON.parse(File.read(profile_path))
        reason = current_profile_problem(entry, member, profile)
        if reason
          review << [member["tas id"], member["name"], entry[:url], reason]
          next
        end
        photo = profile.fetch("photo")
        linked = links[member["tas id"]]
        person_id = linked || (9_000_000 + Integer(member["tas id"], 10)).to_s
        staged = write_photo(person_id, photo, linked: !linked.nil?, colour: true)
        manifest << [member["tas id"], member["name"], person_id, entry[:url], photo["url"],
                     linked ? "yes" : "no", staged ? "staged" : "already exists"]
      end
      unless @ids
        entries.each do |entry|
          next if members.one? { |member| current_name(member["name"]) == current_name(entry[:name]) }

          review << ["", entry[:name], entry[:url], "index name is missing or ambiguous in local current members"]
        end
      end
      FileUtils.mkdir_p(@output)
      CSV.open(File.join(@output, "review.csv"), "w") do |csv|
        csv << ["tas id", "name", "url", "reason"]
        review.each { |row| csv << row }
      end
      CSV.open(File.join(@output, "manifest.csv"), "w") do |csv|
        csv << ["tas id", "name", "person id", "profile source", "photo source", "linked", "status"]
        manifest.each { |row| csv << row }
      end
      puts "Matched #{manifest.size} people, staged #{manifest.count { |row| row.last == 'staged' }} photos; #{review.size} need review"
    end

    private

    def current_name(name)
      normalize(name).tr("’", "'").sub(/\Athe honourable /, "").sub(/\s+mp\z/, "")
    end

    def current_entries(record)
      Nokogiri::HTML(record.fetch("html")).css(%(main a[href*="#{CURRENT_PROFILE}"])).map do |link|
        url = URI.join(record.fetch("url"), link["href"]).to_s
        valid_url!(url, CURRENT_PROFILE)
        { name: link.text.strip, url: url }
      end.uniq
    end

    def current_heading_matches?(name, heading)
      expected = current_name(name).split
      actual = current_name(heading).tr("()", "").split
      return false if expected.empty? || actual.empty? || expected.last != actual.last
      return false if expected.first != actual.first && !current_name(heading).include?("(#{expected.first})")

      expected.all? do |word|
        position = actual.index(word)
        position && actual.shift(position + 1)
      end
    end

    def current_profile_problem(entry, member, profile)
      doc = Nokogiri::HTML(profile.fetch("html"))
      heading = doc.at_css("main h1")&.text.to_s.strip
      return "current profile name differs from index" unless current_heading_matches?(entry[:name], heading)

      electorate = doc.css("main a").select { |link| link["href"].to_s.include?("Divisions.html#") }.map { |link| link.text.strip }
      return "current profile electorate differs from local data" unless electorate == [member["electorate"]]
      return "photo download incomplete" if profile["photo_pending"]
      return "current profile has no downloaded photo" unless profile["photo"]

      images = doc.css("main img")
      return "current profile image differs from downloaded photo" unless images.size == 1 &&
                                                                          URI.join(entry[:url], images.first["src"]).to_s == profile["photo"]["url"]

      nil
    end
  end
end

TasBiographies.run(ARGV) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
