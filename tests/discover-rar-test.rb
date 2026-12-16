#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/discover-rar"

class DiscoverRarTest < Minitest::Test
  def macho(arch, minimum)
    cpu = arch == "arm" ? 0x0100000c : 0x01000007
    version = (minimum[0] << 16) | (minimum[1] << 8) | minimum[2]
    [0xfeedfacf, cpu, 0, 2, 1, 24, 0, 0, 0x32, 24, 1, version, version, 0].pack("V*")
  end

  def archive(arch, version, minimum: [11, 0, 0], heading: nil, binary_arch: arch)
    tar_bytes = StringIO.new("".b)
    Gem::Package::TarWriter.new(tar_bytes) do |tar|
      { "rar/rar" => macho(binary_arch, minimum), "rar/unrar" => macho(binary_arch, minimum),
        "rar/whatsnew.txt" => "Version #{heading || version}\n" }.each do |name, bytes|
        tar.add_file_simple(name, 0o644, bytes.bytesize) { |file| file.write(bytes) }
      end
    end
    buffer = StringIO.new("".b)
    Zlib::GzipWriter.wrap(buffer) { |gzip| gzip.write(tar_bytes.string) }
    buffer.string
  end

  def setup
    @archives = {}
    @rows = []
    @current = {}
    add("arm", "1.00", current: true)
    add("intel", "1.00", current: true)
  end

  def add(arch, version, current: false, minimum: [11, 0, 0], heading: nil, binary_arch: arch, prefix: nil)
    prefix ||= arch == "arm" ? "arm" : "x64"
    number = version.delete(".")
    filename = "rarmacos-#{prefix}-#{number}.tar.gz"
    vendor = "https://www.win-rar.com/fileadmin/winrar-versions/#{filename}"
    recipe = "https://www.rarlab.com/rar/#{filename}"
    bytes = archive(arch, version, minimum: minimum, heading: heading, binary_arch: binary_arch)
    sha = Digest::SHA256.hexdigest(bytes)
    @archives[vendor] = bytes
    @archives[recipe] = bytes
    label = arch == "arm" ? "ARM English" : "x64 English 64 bit"
    @rows << "<tr><td><a href=\"#{vendor}\">RAR #{version} for macOS #{label}</a></td><td>macOS</td><td><span class=\"shacontent\">#{sha}</span></td></tr>"
    @current[arch] = { "version" => version, "sha256" => sha, "url" => recipe } if current
    [vendor, sha]
  end

  def discover
    RarDiscovery.discover(@current, @rows.join("\n"), ->(url) { @archives.fetch(url) })
  end

  def test_current_and_independent_updates
    assert_equal %w[current current], discover.values.map { |value| value.fetch("status") }
    add("arm", "1.10")
    result = discover
    assert_equal "verified_update", result.fetch("arm").fetch("status")
    assert_equal "current", result.fetch("intel").fetch("status")
    add("intel", "1.20")
    result = discover
    assert_equal ["1.10", "1.20"], result.values.map { |value| value.fetch("version") }
    assert_equal %w[arm intel], result.values.map { |value| value.fetch("architecture") }
    assert_equal %w[verified_update verified_update], result.values.map { |value| value.fetch("status") }
  end

  def test_missing_architecture_is_blocked_independently
    @rows.pop
    result = discover
    assert_equal "current", result.fetch("arm").fetch("status")
    assert_equal "blocked", result.fetch("intel").fetch("status")
  end

  def test_beta_and_identity_ambiguity_are_blocked
    add("arm", "1.10", heading: "1.10 beta 1")
    assert_match(/identity/, discover.fetch("arm").fetch("reason"))
    @rows << @rows.last.sub("RAR 1.10", "RAR 1.20 beta 1")
    assert_match(/beta/, discover.fetch("arm").fetch("reason"))
    assert_equal "current", discover.fetch("intel").fetch("status")
  end

  def test_missing_artifact_and_checksum_mismatch_are_blocked
    url, = add("arm", "1.10")
    @archives.delete(url)
    assert_equal "blocked", discover.fetch("arm").fetch("status")
    @archives[url] = "wrong bytes"
    assert_match(/checksum mismatch/, discover.fetch("arm").fetch("reason"))
  end

  def test_arm64_filename_and_no_network_are_explicit
    url, = add("arm", "1.10", prefix: "arm64")
    result = discover.fetch("arm")
    assert_equal "verified_update", result.fetch("status")
    assert_equal url, result.fetch("url")
    result = RarDiscovery.discover(@current, @rows.join("\n"), ->(_url) { raise IOError, "network unavailable" })
    assert_equal %w[blocked blocked], result.values.map { |value| value.fetch("status") }
    assert_match(/network unavailable/, result.fetch("arm").fetch("reason"))
  end

  def test_cli_emits_blocked_json_and_nonzero_on_invalid_input
    require "open3"
    stdout, _stderr, status = Open3.capture3(RbConfig.ruby, File.expand_path("../scripts/discover-rar.rb", __dir__), stdin_data: "not json")
    assert_equal 1, status.exitstatus
    assert_equal %w[blocked blocked], JSON.parse(stdout).values.map { |value| value.fetch("status") }
  end

  def test_unsupported_macos_and_wrong_architecture_are_blocked
    add("arm", "1.10", minimum: [12, 0, 0])
    assert_match(/minimum increased/, discover.fetch("arm").fetch("reason"))
    @rows.pop
    add("arm", "1.10", binary_arch: "intel")
    assert_match(/architecture/, discover.fetch("arm").fetch("reason"))
  end

  def test_conflicting_or_malformed_vendor_metadata_is_blocked
    add("arm", "1.10")
    @rows << @rows.last.sub(/\h{64}/, "f" * 64)
    assert_match(/contradictory/, discover.fetch("arm").fetch("reason"))
    @rows.pop
    @rows[-1] = @rows.last.sub("rarmacos-arm-110", "rarmacos-x64-110")
    assert_match(/contradictory vendor URL/, discover.fetch("arm").fetch("reason"))
    @rows[-1] = @rows.last.sub("for macOS", "macOS")
    assert_equal %w[blocked blocked], discover.values.map { |value| value.fetch("status") }
  end

  def test_empty_listing_and_downgrade_are_blocked
    @rows.clear
    assert_equal %w[blocked blocked], discover.values.map { |value| value.fetch("status") }
    setup
    @current["arm"]["version"] = "1.20"
    @current["arm"]["url"] = @current["arm"]["url"].sub("100", "120")
    assert_match(/older/, discover.fetch("arm").fetch("reason"))
  end
end
