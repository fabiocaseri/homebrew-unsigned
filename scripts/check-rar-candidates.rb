#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "discover-rar"

module RarCandidates
  def self.check(current, candidates, predicted, fetcher)
    result = {}
    %w[arm intel].each do |arch|
      old = current.fetch(arch)
      candidate = candidates.fetch(arch)
      recipe = predicted.fetch(arch)
      status = candidate.fetch("status")
      raise "blocked #{arch} candidate" unless %w[current verified_update].include?(status)
      raise "wrong candidate architecture" unless candidate.fetch("architecture") == arch
      version = candidate.fetch("version")
      sha = candidate.fetch("sha256")
      raise "invalid candidate" unless version.match?(/\A\d+\.\d+\z/) && sha.match?(/\A[0-9a-f]{64}\z/)
      comparison = Gem::Version.new(version) <=> Gem::Version.new(old.fetch("version"))
      raise "unexpected #{arch} version" unless (status == "current" && comparison.zero? && version == old.fetch("version")) || (status == "verified_update" && comparison.positive?)
      raise "unexpected #{arch} checksum" if status == "current" && sha != old.fetch("sha256")
      raise "unchanged #{arch} checksum" if status == "verified_update" && sha == old.fetch("sha256")
      raise "candidate and recipe disagree" unless recipe.fetch("version") == version && recipe.fetch("sha256") == sha

      recipe_uri = URI.parse(recipe.fetch("url"))
      vendor_uri = URI.parse(candidate.fetch("url"))
      filename = recipe_uri.path.match(%r{\A/rar/rarmacos-(arm|arm64|x64)-(\d+)\.tar\.gz\z})
      raise "untrusted recipe artifact" unless recipe_uri.is_a?(URI::HTTPS) && recipe_uri.host == "www.rarlab.com" && recipe_uri.port == 443 && !recipe_uri.userinfo && !recipe_uri.query && !recipe_uri.fragment && filename && RarDiscovery::ARCHES.fetch(arch).include?(filename[1]) && filename[2] == version.delete(".")
      raise "untrusted vendor artifact" unless vendor_uri.is_a?(URI::HTTPS) && vendor_uri.host == "www.win-rar.com" && vendor_uri.port == 443 && !vendor_uri.userinfo && !vendor_uri.query && !vendor_uri.fragment && vendor_uri.path.start_with?("/fileadmin/winrar-versions/")
      raise "artifact filename mismatch" unless File.basename(recipe_uri.path) == File.basename(vendor_uri.path)
      raise "recipe artifact checksum mismatch" unless Digest::SHA256.hexdigest(fetcher.call(recipe_uri.to_s)) == sha
      result[arch] = { "current" => old.fetch("version"), "latest" => version, "sha256" => sha, "status" => status }
    end
    result
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    abort "Usage: #{$PROGRAM_NAME} <current.json> <candidates.json> <predicted.json>" unless ARGV.length == 3
    inputs = ARGV.map { |path| JSON.parse(File.read(path)) }
    puts JSON.generate(RarCandidates.check(*inputs, RarDiscovery.method(:fetch)))
  rescue StandardError => e
    warn "RAR artifact verification failed: #{e.message}"
    exit 1
  end
end
