#!/usr/bin/env ruby
# frozen_string_literal: true

require "bundler/setup"
require "csv"
require "fileutils"
require "logger"
require "optparse"
require "rmagick"
require_relative "lib/configuration"
require_relative "lib/vic_members_fetcher"

# Puts the photo on the Parliament of Victoria's profile page of each member in data/vic into twfy's images folder, in the three sizes the
# federal photos come in, named by their OpenAustralia person id. A linked person's federal photo is kept.
class VicPhotos
  # Width and height of each size, as member-images.rb makes them for federal members.
  SIZES = { "mps" => [44, 59], "mpsL" => [88, 118], "mpsXL" => [150, 200] }.freeze

  def self.parse_args(args)
    options = {}
    OptionParser.new do |opts|
      opts.banner = "Usage: bundle exec ./vic-photos.rb [--output-dir=PATH] [--force]"
      opts.on("--output-dir=PATH", "Write into PATH/{mps,mpsL,mpsXL} instead of twfy's FILEIMAGEPATH") do |path|
        options[:output] = path
      end
      opts.on("--force", "Fetch every profile page and photo again, even one already there; a linked person's federal photo is still kept") do
        options[:force] = true
      end
    end.parse!(args)
    options
  end

  def initialize(output: nil, fetcher: VicMembersFetcher.new(cache_dir: File.join(__dir__, "tmp", "vic-members")),
                 data_dir: File.join(__dir__, "data"), logger: Logger.new($stdout), force: false)
    @output = output || Configuration.new.file_image_path
    @fetcher = fetcher
    @data_dir = data_dir
    @logger = logger
    @force = force
  end

  def run
    SIZES.each_key { |size| FileUtils.mkdir_p(File.join(@output, size)) }
    counts = Hash.new(0)
    @fetcher.profiles.sort.each do |vic_id, profile|
      outcome = place(vic_id, profile)
      counts[outcome] += 1
    end
    puts "Wrote #{counts[:written]} photos, kept #{counts[:already]} already there and #{counts[:kept_federal]} " \
         "federal photos, found no photo for #{counts[:no_photo]}, " \
         "skipped #{counts[:not_in_data]} people not in data/vic"
  end

  private

  def place(vic_id, profile)
    unless names.key?(vic_id)
      @logger.info "Member #{vic_id}: not in data/vic, skipped"
      return :not_in_data
    end

    linked = links[vic_id]
    person_id = linked || (VicMembersFetcher::ID_OFFSET + vic_id)
    label = "#{person_id} #{names[vic_id]}"
    if linked && photo?(linked)
      @logger.info "#{label}: kept the federal photo"
      return :kept_federal
    end
    if !@force && every_size?(person_id)
      @logger.info "#{label}: already there"
      return :already
    end

    path = @fetcher.profile_photo(vic_id, profile, refresh: @force)
    unless path
      @logger.info "#{label}: no photo on the profile page"
      return :no_photo
    end

    write(person_id, @fetcher.photo(path))
    @logger.info "#{label}: wrote"
    :written
  end

  def names
    @names ||= CSV.read(File.join(@data_dir, "vic/people.csv"), headers: true)
                  .to_h { |row| [row["vic id"].to_i, "#{row['first name']} #{row['last name']}"] }
  end

  # Federal person ids of linked people, by vic id.
  def links
    @links ||= CSV.read(File.join(@data_dir, "person-links.csv"), headers: true)
                  .select { |row| row["state"] == "VIC" }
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
    raise "Unexpected image type for person #{person_id}: #{image.format}" unless %w[JPEG PNG].include?(image.format)

    SIZES.each do |size, (width, height)|
      file = File.join(@output, size, "#{person_id}.jpg")
      image.resize_to_fill(width, height).write("#{file}.tmp") { |info| info.format = "JPEG" }
      File.rename("#{file}.tmp", file)
    end
  ensure
    image&.destroy!
  end
end

VicPhotos.new(**VicPhotos.parse_args(ARGV)).run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
