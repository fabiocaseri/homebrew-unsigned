#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/check-rar-candidates"

class CheckRarCandidatesTest < Minitest::Test
  def setup
    @current = {}
    @candidates = {}
    @predicted = {}
    @bytes = {}
    %w[arm intel].each { |arch| candidate(arch, "7.23", "current") }
  end

  def candidate(arch, version, status)
    prefix = arch == "intel" ? "x64" : (version == "7.23" ? "arm" : "arm64")
    filename = "rarmacos-#{prefix}-#{version.delete('.')}.tar.gz"
    url = "https://www.rarlab.com/rar/#{filename}"
    payload = "#{arch}-#{version}"
    sha = Digest::SHA256.hexdigest(payload)
    @bytes[url] = payload
    @current[arch] ||= { "version" => "7.23", "sha256" => sha, "url" => url }
    @candidates[arch] = { "architecture" => arch, "version" => version, "sha256" => sha,
                          "url" => "https://www.win-rar.com/fileadmin/winrar-versions/#{filename}", "status" => status }
    @predicted[arch] = { "version" => version, "sha256" => sha, "url" => url }
  end

  def check
    RarCandidates.check(@current, @candidates, @predicted, ->(url) { @bytes.fetch(url) })
  end

  def test_current_arm_intel_both_and_divergent
    assert_equal %w[current current], check.values.map { |value| value.fetch("status") }
    candidate("arm", "7.30", "verified_update")
    assert_equal %w[verified_update current], check.values.map { |value| value.fetch("status") }
    candidate("arm", "7.23", "current")
    candidate("intel", "7.30", "verified_update")
    assert_equal %w[current verified_update], check.values.map { |value| value.fetch("status") }
    candidate("arm", "7.40", "verified_update")
    assert_equal ["7.40", "7.30"], check.values.map { |value| value.fetch("latest") }
    candidate("intel", "7.40", "verified_update")
    assert_equal %w[verified_update verified_update], check.values.map { |value| value.fetch("status") }
  end

  def test_rejects_blocked_wrong_architecture_filename_and_checksum
    @candidates["arm"]["status"] = "blocked"
    assert_raises(RuntimeError) { check }
    @candidates["arm"]["status"] = "current"
    @candidates["arm"]["architecture"] = "intel"
    assert_raises(RuntimeError) { check }
    @candidates["arm"]["architecture"] = "arm"
    @candidates["arm"]["url"] = @candidates["arm"]["url"].sub("arm-723", "arm64-723")
    assert_raises(RuntimeError) { check }
    candidate("arm", "7.23", "current")
    @bytes[@predicted["arm"]["url"]] = "wrong"
    assert_raises(RuntimeError) { check }
  end

  def test_rejects_downgrade_and_changed_unchanged_checksum
    candidate("arm", "7.22", "verified_update")
    assert_raises(RuntimeError) { check }
    candidate("arm", "7.23", "current")
    @current["arm"]["sha256"] = "0" * 64
    assert_raises(RuntimeError) { check }
  end

  def test_rejects_an_update_with_unchanged_checksum
    candidate("arm", "7.30", "verified_update")
    @candidates["arm"]["sha256"] = @current["arm"]["sha256"]
    @predicted["arm"]["sha256"] = @current["arm"]["sha256"]
    assert_raises(RuntimeError) { check }
  end
end
