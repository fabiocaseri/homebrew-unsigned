#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "cask/cask_loader"

source = File.read(ARGV.fetch(0))
targets = ARGV[1] && JSON.parse(File.read(ARGV[1]))
if targets
  %w[arm intel].each do |arch|
    candidate = targets.fetch(arch)
    abort "Blocked #{arch} candidate" unless %w[current verified_update].include?(candidate.fetch("status"))
    version = candidate.fetch("version")
    sha = candidate.fetch("sha256")
    abort "Invalid #{arch} candidate" unless version.match?(/\A\d+\.\d+\z/) && sha.match?(/\A[0-9a-f]{64}\z/)
    pattern = /^  on_#{arch} do\n    version "[^"]+"\n    sha256 "[0-9a-f]{64}"\n/
    abort "Ambiguous #{arch} block" unless source.scan(pattern).length == 1 && source.scan(/^[ \t]*on_#{arch}\b/).length == 1
    source.sub!(pattern) { "  on_#{arch} do\n    version \"#{version}\"\n    sha256 \"#{sha}\"\n" }
  end
end

result = {}
%w[arm intel].each do |arch|
  Homebrew::SimulateSystem.with(os: MacOS.version.to_sym, arch: arch.to_sym) do
    cask = Cask::CaskLoader.from_content(source)
    result[arch] = { "version" => cask.version.to_s, "url" => cask.url.to_s, "sha256" => cask.sha256.to_s }
  end
end
puts JSON.generate(result)
