#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "csv"
require "fileutils"
require "optparse"
require "rmagick"
require_relative "lib/configuration"
require_relative "lib/wa_members_fetcher"

# Puts the photo the Parliament of Western Australia's Biographical Register shows of each member in data/wa into
# twfy's images folder, in the three sizes the federal photos come in, named by their OpenAustralia person id. A linked
# person's federal photo is kept.
class WaPhotos
  # Width and height of each size, as member-images.rb makes them for federal members.
  SIZES = { "mps" => [44, 59], "mpsL" => [88, 118], "mpsXL" => [150, 200] }.freeze

  def self.parse_args(args)
    options = {}
    OptionParser.new do |opts|
      opts.banner = "Usage: bundle exec ./wa-photos.rb [--output-dir=PATH]"
      opts.on("--output-dir=PATH", "Write into PATH/{mps,mpsL,mpsXL} instead of twfy's FILEIMAGEPATH") do |path|
        options[:output] = path
      end
    end.parse!(args)
    options
  end

  # The fetcher keeps each register entry in tmp/wa-members, as fetch-wa-members.rb does, so an entry already there is
  # read from there. It waits a second before each request, as the site's firewall turns away bursts.
  def initialize(output: nil, fetcher: WaMembersFetcher.new(cache_dir: File.join(__dir__, "tmp", "wa-members"), delay: 1),
                 data_dir: File.join(__dir__, "data"))
    @output = output || Configuration.new.file_image_path
    @fetcher = fetcher
    @data_dir = data_dir
  end

  def run
    SIZES.each_key { |size| FileUtils.mkdir_p(File.join(@output, size)) }
    counts = Hash.new(0)
    wa_ids.each do |wa_id|
      # Early officeholders have local IDs without a Biographical Register page.
      next if wa_id.between?(900_010, 900_450)

      linked = links[wa_id]
      next counts[:kept_federal] += 1 if linked && photo?(linked)

      person_id = linked || (WaMembersFetcher::ID_OFFSET + wa_id)
      next counts[:already] += 1 if every_size?(person_id)

      bytes = @fetcher.photo(wa_id)
      next counts[:no_photo] += 1 unless bytes

      write(person_id, bytes)
      counts[:written] += 1
    end
    puts "Wrote #{counts[:written]} photos, kept #{counts[:already]} already there and #{counts[:kept_federal]} " \
         "federal photos, found no photo for #{counts[:no_photo]} people"
  ensure
    @fetcher.close
  end

  private

  def wa_ids
    CSV.read(File.join(@data_dir, "wa/people.csv"), headers: true).map { |row| row["wa id"].to_i }.sort
  end

  # Federal person ids of linked people, by wa id.
  def links
    @links ||= CSV.read(File.join(@data_dir, "person-links.csv"), headers: true)
                  .select { |row| row["state"] == "WA" }
                  .to_h { |row| [row["state id"].to_i, row["person id"].to_i] }
  end

  def photo?(person_id)
    Dir.glob(File.join(@output, "mps", "#{person_id}.{jpg,jpeg,png}")).any?
  end

  # As member-images.rb does, a photo is only fetched again once a size is missing.
  def every_size?(person_id)
    SIZES.each_key.all? { |size| File.exist?(File.join(@output, size, "#{person_id}.jpg")) }
  end

  def write(person_id, bytes)
    image = Magick::Image.from_blob(bytes).first
    raise "Unexpected image type for person #{person_id}: #{image.format}" unless %w[JPEG GIF PNG].include?(image.format)

    SIZES.each do |size, (width, height)|
      file = File.join(@output, size, "#{person_id}.jpg")
      image.resize_to_fill(width, height).write("#{file}.tmp") { |info| info.format = "JPEG" }
      File.rename("#{file}.tmp", file)
    end
  ensure
    image&.destroy!
  end
end

WaPhotos.new(**WaPhotos.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
