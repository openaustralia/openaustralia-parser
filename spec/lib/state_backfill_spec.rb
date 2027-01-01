# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "state_backfill"

RSpec.describe StateBackfill do
  let(:root) { Dir.mktmpdir }
  let(:date) { Date.new(1992, 6, 1) }
  let(:loads) { [] }
  let(:inventory) { { "assembly" => {}, "council" => {} } }
  let(:loader) do
    lambda { |path, _day|
      loads << path
      3
    }
  end

  def assembly = "nsw_legislative_assembly_debates"
  def council = "nsw_legislative_council_debates"

  after { FileUtils.remove_entry(root) }

  def plan(**)
    described_class.new(root: root, inventory: inventory, load_day: loader, **)
  end

  def offer(job, folder = assembly, day = date, version: "v1", draft: false)
    job.offer(day, folder, version, draft: draft) do
      dir = File.join(root, "orig", folder, day.to_s)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "event.json"), "{}")
    end
  end

  def run_job(job)
    result = nil
    expect { result = job.run }.to output.to_stdout
    result
  end

  it "backfills each chamber independently even after the database loses a previously loaded day" do
    first = plan
    offer(first)
    offer(first, council)
    run_job(first)
    inventory["assembly"][date.to_s] = { "status" => "final", "count" => 3 }
    second = plan
    offer(second)
    offer(second, council)
    run_job(second)
    expect(loads.map { |dir| File.basename(File.dirname(dir)) }).to eq([assembly, council, council])
  end

  it "leaves out days outside the dates" do
    job = plan(dates: date..date)
    [date - 1, date, date + 1].each { |day| offer(job, assembly, day) }
    run_job(job)
    expect(loads.map { |dir| File.basename(dir) }).to eq([date.to_s])
  end

  it "repairs a partial final then skips the restored day" do
    [nil, 2, 3].each do |count|
      inventory["assembly"][date.to_s] = { "status" => "final", "count" => count } if count
      job = plan
      offer(job)
      run_job(job)
    end
    expect(loads.size).to eq(2)
  end

  it "refreshes proofs, changed final listings and unknown status, without replacing a final with a proof" do
    %w[missing refresh final changed proof].each do |status|
      inventory["assembly"][date.to_s] = { "status" => %w[changed proof].include?(status) ? "final" : status, "count" => 3 }
      job = plan
      offer(job, version: status == "changed" ? "v2" : "v1", draft: status == "proof")
      run_job(job)
    end
    expect(loads.size).to eq(3)
  end

  it "continues past a listing failure and a broken day, reporting failure" do
    job = plan
    expect { job.listing(1991) { raise "bad listing" } }.to output(/bad listing/).to_stderr
    offer(job, council)
    job.offer(date, assembly, {}) { raise "bad PDF" }
    expect { expect(run_job(job)).to eq(1) }.to output(/bad PDF/).to_stderr
    expect(loads.size).to eq(1)
  end

  it "does not mark a failed replacement current" do
    inventory["assembly"][date.to_s] = { "status" => "final", "count" => 3 }
    failed = plan(load_day: ->(_, _) { false })
    offer(failed)
    expect { run_job(failed) }.to output(/Load failed/).to_stderr
    retry_job = plan
    offer(retry_job)
    run_job(retry_job)
    expect(loads.size).to eq(1)
  end

  it "moves past a persistent proof on a bounded run" do
    inventory["assembly"][date.to_s] = { "status" => "refresh", "count" => 3 }
    2.times do
      job = plan(limit: 1)
      offer(job)
      offer(job, assembly, date - 1)
      run_job(job)
    end
    expect(loads.map { |dir| File.basename(dir) }).to eq([date.to_s, (date - 1).to_s])
  end

  [2, 3].each do |limit|
    it "reserves a retry among #{limit} slots even with a large backlog" do
      failed = plan(load_day: ->(_, _) { false })
      offer(failed)
      expect { run_job(failed) }.to output(/Load failed/).to_stderr
      job = plan(limit: limit)
      20.times { |i| offer(job, assembly, date - i) }
      run_job(job)
      expect(loads.map { |path| File.basename(path) }).to eq(limit.times.map { |i| (date - i).to_s })
    end
  end

  it "alternates new days and retries across single-slot runs without changing a dry run" do
    initial = plan
    offer(initial)
    run_job(initial)
    [false, true, false, false].each do |dry_run|
      job = plan(limit: 1, dry_run: dry_run)
      20.times { |i| offer(job, assembly, date - i) }
      run_job(job)
    end
    expect(loads.map { |path| File.basename(path) }).to eq([date, date - 1, date, date - 2].map(&:to_s))
  end

  it "rotates bounded correction checks through final days" do
    dates = [date, date - 1]
    first = plan
    dates.each { |day| offer(first, assembly, day) }
    run_job(first)
    checked = []
    dates.each do |day|
      inventory["assembly"][day.to_s] = { "status" => "final", "count" => 3 }
      FileUtils.touch(File.join(root, "state-imports", assembly, day.to_s), mtime: Time.at(day.jd))
    end
    2.times do
      job = plan(limit: 1)
      dates.each do |day|
        job.offer(day, assembly, "v1", changed: lambda {
          checked << day
          false
        }) { raise "unexpected download" }
      end
      expect(run_job(job)).to eq(0)
    end
    expect(checked).to match_array(dates)
    expect(loads.size).to eq(2)
  end

  it "lists all missing days in dry runs without saving or loading" do
    job = plan(dry_run: true, limit: 1)
    offer(job)
    offer(job, council)
    expect { job.run }.to output(/2 chamber days pending/).to_stdout
    expect(Dir.children(root)).to be_empty
    expect(loads).to be_empty
  end
end
