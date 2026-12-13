# frozen_string_literal: true

# Called from:
#   twfy/scripts/morningupdate:73:
#     (cd ../../openaustralia-parser; bundle exec sitemap.rb)
#   README.md:146: Known issue with PINGMYMAP_API_URL constant
#
# Reads from DB (hansard, member, comments tables).
# Writes sitemap.xml and sitemaps/sitemapN.xml.gz files.
# No --no-load needed (no perl/php calls).
# No VCR needed (no external HTTP — all DB reads).

require "nokogiri"
require "fileutils"
require "zlib"
require "uri"

require_relative "../spec_helper"
require_relative "../../sitemap"

RSpec.describe "sitemap.rb", :integration do
  let(:script) { "sitemap.rb" }
  let(:script_path) { File.expand_path("../../#{script}", __dir__) }
  let(:output_dir) { File.expand_path("../../tmp/output/sitemap", __dir__) }
  # A trailing slash is required
  let(:args) { %W[--output-dir #{output_dir}/] }

  before { FileUtils.mkdir_p(output_dir) }
  after { FileUtils.rm_rf(output_dir) }

  it "loads without syntax errors" do
    output = `ruby -c #{script_path} 2>&1`
    expect($CHILD_STATUS.exitstatus).to eq(0)
    expect(output).to match(/Syntax OK/)
  end

  it "runs without errors" do
    output = `bin/run #{script} #{args.join(" ")} 2>&1`
    expect($CHILD_STATUS.exitstatus).to eq(0),
                                        "Failed (non zero status: #{$CHILD_STATUS.exitstatus}) " \
                                          "with output:\n#{output}"
    expect(output).to match(/Done! sitemap generated under/)
  end

  def parse_sitemap_index(path)
    Nokogiri::XML(File.read(path)) { |cfg| cfg.strict }
  end

  it "sitemap.xml has one <sitemap> entry per generated file" do
    output = `bin/run #{script} #{args.join(" ")} 2>&1`
    doc = parse_sitemap_index(File.join(output_dir, "sitemap.xml"))
    locs = doc.remove_namespaces!.xpath("//sitemap/loc").map(&:text)

    gz_files = Dir.glob(File.join(output_dir, "sitemaps", "*.xml.gz")).sort

    expect(locs.length).to eq(gz_files.length)
    locs.each do |loc|
      filename = File.basename(URI.parse(loc).path)
      expect(File).to exist(File.join(output_dir, "sitemaps", filename)), "Had output:\n#{output}"
    end
  end

  it "each sitemap file is valid gzip and well-formed urlset XML" do
    output = `bin/run #{script} #{args.join(" ")} 2>&1`
    Dir.glob(File.join(output_dir, "sitemaps", "*.xml.gz")).each do |gz_path|
      xml = Zlib::GzipReader.open(gz_path) { |f| f.read }
      doc = Nokogiri::XML(xml) { |cfg| cfg.strict }
      expect(doc.errors).to be_empty, "Had output:\n#{output}"
      expect(doc.root.name).to eq("urlset"), "Had output:\n#{output}"
      expect(doc.root.namespace.href).to eq("http://www.sitemaps.org/schemas/sitemap/0.9"),
                                         "Had output:\n#{output}"
    end
  end

  describe "uses db", :db do
    before do
      fake_news = [
        SitemapGenerator::News.new("A title", "2010-11-12 13:14:00"),
        SitemapGenerator::News.new("B title", "2011-12-13 14:15:00")
      ]
      allow(SitemapGenerator::News).to receive(:find_all).and_return(fake_news)
    end

    it "exits successfully and produces sitemap.xml" do
      output = capture_stdout_and_stderr { SitemapGenerator.new(args).run }
      expect(output).to include("Done! sitemap generated under #{output_dir}")
      sitemap = File.join(output_dir, "sitemap.xml")
      expect(File).to exist(sitemap)
    end

    it "sitemap.xml is valid XML with sitemapindex root" do
      output = capture_stdout_and_stderr { SitemapGenerator.new(args).run }
      expect(output).to include("Writing sitemap file")
      expect(output).to include("#{output_dir}/sitemaps/sitemap1.xml.gz")
      sitemap = File.join(output_dir, "sitemap.xml")
      content = File.read(sitemap)
      expect(content).to include("<sitemapindex")
      expect(content).to include("sitemaps.org/schemas/sitemap")
    end

    it "produces at least one compressed sitemap file" do
      capture_stdout_and_stderr { SitemapGenerator.new(args).run }
      sitemaps_dir = File.join(output_dir, "sitemaps")
      gz_files = Dir.glob("#{sitemaps_dir}/*.xml.gz")
      expect(gz_files).not_to be_empty
    end

    context "with state rows" do
      let(:urls) do
        capture_stdout_and_stderr { SitemapGenerator.new(args).run }
        Dir.glob(File.join(output_dir, "sitemaps", "*.xml.gz")).flat_map do |path|
          Nokogiri::XML(Zlib::GzipReader.open(path, &:read)).remove_namespaces!.xpath("//url/loc").map(&:text)
        end
      end

      before do
        # Keeps the generator on this transaction's connection, so it sees the rows below.
        allow(ActiveRecord::Base).to receive(:establish_connection)
        conn = ActiveRecord::Base.connection
        conn.execute(<<~SQL)
          INSERT INTO `hansard` (`epobject_id`, `gid`, `htype`, `speaker_id`, `major`, `section_id`, `subsection_id`, `hpos`,
                                 `hdate`, `htime`, `source_url`, `minor`, `created`, `modified`)
          VALUES (9900001, 'uk.org.publicwhip/nsw/2030-03-05.1.1', 12, 0, 301, 0, 0, 1,
                  '2030-03-05', '10:00:00', '', 0, '2030-03-05 10:00:00', '2030-03-05 10:00:00')
        SQL
        conn.execute(<<~SQL)
          INSERT INTO `member` (`member_id`, `house`, `first_name`, `last_name`, `constituency`, `party`, `entered_house`,
                                `left_house`, `entered_reason`, `left_reason`, `person_id`, `title`, `lastupdate`)
          VALUES (3000011, 3, 'Sam', 'Sample', 'Exampletown', 'Example Party', '2030-01-01', '9999-12-31',
                  'general_election', 'still_in_office', 3000001, '', '2030-01-01 00:00:00'),
                 (9900001, 1, 'Pat', 'Placeholder', 'Fictional', 'Example Party', '2001-01-01', '2004-01-01',
                  'general_election', 'retired', 19999, '', '2004-01-01 00:00:00'),
                 (3000021, 3, 'Pat', 'Placeholder', 'Exampleville', 'Example Party', '2030-01-01', '9999-12-31',
                  'general_election', 'still_in_office', 19999, '', '2030-01-01 00:00:00')
        SQL
      end

      it "finishes the sitemap" do
        expect(capture_stdout_and_stderr { SitemapGenerator.new(args).run }).to include("Done! sitemap generated under")
      end

      it "leaves out state debates" do
        expect(urls.grep(/9900001|2030-03-05/)).to be_empty
      end

      it "leaves out state-only members" do
        expect(urls.grep(/sam_sample/)).to be_empty
      end

      it "gives a linked person their federal page" do
        expect(urls).to include(a_string_ending_with("/mp/pat_placeholder/fictional"))
      end
    end
  end
end
