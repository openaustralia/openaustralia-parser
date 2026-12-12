#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "base64"
require "csv"
require "digest"
require "json"
require "optparse"
require "rmagick"

class NswPhotos
  def self.parse_args(args)
    options = {}
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: bundle exec ruby nsw-photos.rb --input=PATH --output-dir=PATH"
      opts.on("--input=PATH", "Saved browser result or JSON containing NSW member photos") { |path| options[:input] = path }
      opts.on("--output-dir=PATH", "Existing empty directory for staged photos") { |path| options[:output] = path }
    end
    parser.parse!(args)
    abort(parser.to_s) unless options[:input] && options[:output] && args.empty?
    [options[:input], options[:output]]
  end

  def initialize(input, output)
    @input = input
    @output = output
  end

  def run
    text = File.read(@input)
    text = text.delete_prefix("Result: ").split("\nPage Title:", 2).first if text.start_with?("Result: ")
    items = JSON.parse(text)
    raise "No member photos found" if items.empty?

    people = CSV.read(File.join(__dir__, "data/nsw/people.csv"), headers: true).map { |row| row["nsw id"] }
    links = CSV.read(File.join(__dir__, "data/person-links.csv"), headers: true)
               .select { |row| row["state"] == "NSW" }
               .to_h { |row| [row["state id"], row["person id"]] }

    seen = {}
    photos = items.map do |item|
      nsw_id = item.fetch("id")
      raise "Unknown NSW member ID: #{nsw_id}" unless nsw_id.match?(/\A\d+\z/) && people.include?(nsw_id)

      person_id = links.fetch(nsw_id) { (3_000_000 + nsw_id.to_i).to_s }
      raise "Invalid or duplicate person ID: #{person_id}" unless person_id.match?(/\A\d+\z/) && !seen[person_id]

      seen[person_id] = true
      source = item.fetch("src")
      prefix = "data:image/jpg;base64,"
      raise "Unexpected image type for NSW member #{nsw_id}" unless source.start_with?(prefix)

      bytes = Base64.strict_decode64(source.delete_prefix(prefix).gsub(/\s+/, ""))
      image = Magick::Image.from_blob(bytes).first
      extension = { "JPEG" => "jpg", "PNG" => "png" }.fetch(image.format)
      image.destroy!
      filename = "#{person_id}.#{extension}"
      raise "File already exists: #{filename}" if File.exist?(File.join(@output, filename))

      [person_id, nsw_id, item.fetch("name"), filename, bytes]
    end

    manifest_path = File.join(@output, "manifest.csv")
    raise "File already exists: #{manifest_path}" if File.exist?(manifest_path)

    photos.each do |_, _, _, filename, bytes|
      File.open(File.join(@output, filename), File::WRONLY | File::CREAT | File::EXCL, 0o644) { |f| f.write(bytes) }
    end
    manifest = CSV.generate do |csv|
      csv << %w[person_id nsw_id name file sha256]
      photos.each { |person_id, nsw_id, name, filename, bytes| csv << [person_id, nsw_id, name, filename, Digest::SHA256.hexdigest(bytes)] }
    end
    File.open(manifest_path, File::WRONLY | File::CREAT | File::EXCL, 0o644) { |f| f.write(manifest) }
    puts "Staged and validated #{photos.length} original images"
  end
end

NswPhotos.new(*NswPhotos.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
