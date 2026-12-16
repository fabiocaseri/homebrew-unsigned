#!/usr/bin/env ruby
# frozen_string_literal: true

require "cgi"
require "digest"
require "json"
require "net/http"
require "rubygems/package"
require "rubygems/version"
require "stringio"
require "uri"
require "zlib"

# The caller supplies the current recipe's evaluated version, URL and SHA-256
# for each architecture. Published candidates come only from the vendor page.
module RarDiscovery
  LISTING = "https://www.win-rar.com/download.html".freeze
  MAX_BYTES = 20 * 1024 * 1024
  ARCHES = { "arm" => ["arm", "arm64"], "intel" => ["x64"] }.freeze
  HOSTS = %w[www.win-rar.com www.rarlab.com].freeze

  def self.fetch(url, redirects = 0)
    uri = URI.parse(url)
    raise "untrusted URL" unless uri.is_a?(URI::HTTPS) && HOSTS.include?(uri.host) && uri.port == 443 && !uri.userinfo
    raise "too many redirects" if redirects > 3

    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.open_timeout = 15
    http.read_timeout = 30
    result = nil
    http.start do |connection|
      connection.request(Net::HTTP::Get.new(uri.request_uri)) do |response|
        case response
        when Net::HTTPSuccess
          result = +"".b
          response.read_body do |chunk|
            result << chunk
            raise "response exceeds size limit" if result.bytesize > MAX_BYTES
          end
        when Net::HTTPRedirection
          location = response["location"] or raise "redirect missing location"
          result = URI.join(uri, location).to_s
        else
          raise "HTTP #{response.code}"
        end
      end
    end
    result.is_a?(String) && result.start_with?("https://") ? fetch(result, redirects + 1) : result
  end

  def self.listing_candidates(html)
    candidates = { "arm" => [], "intel" => [] }
    errors = {}
    html.scan(/<tr\b[^>]*>.*?<\/tr\s*>/im).each do |row|
      text = CGI.unescapeHTML(row.gsub(/<[^>]*>/, " ")).gsub(/\s+/, " ").strip
      next unless text.match?(/\bRAR\b.*\bfor macOS\b/i) || row.match?(/rarmacos-/i)

      arch = if text.match?(/for macOS\s+ARM(?:64)?\b/i)
        "arm"
      elsif text.match?(/for macOS\s+x64\b/i)
        "intel"
      end
      raise "unrecognized macOS RAR architecture" unless arch
      begin
        raise "beta or ambiguous release in vendor listing for #{arch}" if text.match?(/\b(?:beta|alpha|rc|preview)\b/i)

        label = text.match(/\bRAR\s+(\d+\.\d+)\s+for macOS\s+(?:ARM(?:64)?|x64)\s+English\b/i)
        hrefs = row.scan(/href\s*=\s*["']([^"']+)["']/i).flatten
        hashes = row.scan(/<span\b[^>]*class=["']shacontent["'][^>]*>\s*([0-9a-f]{64})\s*<\/span>/i).flatten
        raise "malformed vendor listing for #{arch}" unless label && hrefs.length == 1 && hashes.length == 1 && text.match?(/\bmacOS\b/)

        url = CGI.unescapeHTML(hrefs.first)
        uri = URI.parse(url)
        filename = uri.path.match(%r{\A/fileadmin/winrar-versions/rarmacos-(arm64|arm|x64)-(\d+)\.tar\.gz\z})
        unless uri.is_a?(URI::HTTPS) && uri.host == "www.win-rar.com" && uri.port == 443 && !uri.userinfo && !uri.query && !uri.fragment && filename && ARCHES.fetch(arch).include?(filename[1]) && filename[2] == label[1].delete(".")
          raise "contradictory vendor URL for #{arch}"
        end
        candidates.fetch(arch) << { "version" => label[1], "url" => url, "sha256" => hashes.first.downcase }
      rescue StandardError => e
        errors[arch] = e.message
      end
    end
    candidates.each do |arch, releases|
      errors[arch] ||= "no stable vendor release for #{arch}" if releases.empty?
      releases.group_by { |release| release.fetch("version") }.each_value do |duplicates|
        errors[arch] ||= "contradictory vendor releases for #{arch}" if duplicates.uniq.length != 1
      end
    end
    [candidates, errors]
  end

  def self.minimum_macos(binary, arch)
    raise "invalid Mach-O header" unless binary.bytesize >= 32
    magic, cpu, _, filetype, count, size = binary.unpack("V6")
    expected_cpu = arch == "arm" ? 0x0100000c : 0x01000007
    raise "wrong Mach-O architecture or type" unless magic == 0xfeedfacf && cpu == expected_cpu && filetype == 2
    raise "invalid Mach-O load commands" if count > 4096 || size > binary.bytesize - 32

    offset = 32
    versions = []
    count.times do
      raise "truncated Mach-O command" if offset + 8 > 32 + size
      command, length = binary.byteslice(offset, 8).unpack("V2")
      raise "invalid Mach-O command size" if length < 8 || offset + length > 32 + size
      if command == 0x32
        raise "invalid Mach-O build version" if length < 24
        platform, minimum = binary.byteslice(offset + 8, 8).unpack("V2")
        raise "not a macOS binary" unless platform == 1
        versions << minimum
      elsif command == 0x24
        raise "invalid Mach-O minimum version" if length < 16
        versions << binary.byteslice(offset + 8, 4).unpack1("V")
      end
      offset += length
    end
    raise "ambiguous Mach-O minimum macOS" unless offset == 32 + size && versions.length == 1
    value = versions.first
    [value >> 16, (value >> 8) & 255, value & 255]
  end

  def self.inspect_archive(bytes, expected_sha, version, arch)
    raise "checksum mismatch" unless Digest::SHA256.hexdigest(bytes) == expected_sha
    files = {}
    total_size = 0
    Zlib::GzipReader.wrap(StringIO.new(bytes)) do |gzip|
      Gem::Package::TarReader.new(gzip) do |tar|
        tar.each do |entry|
          total_size += entry.size
          raise "archive exceeds size limit" if total_size > MAX_BYTES * 3
          next unless %w[rar/rar rar/unrar rar/whatsnew.txt].include?(entry.full_name)
          raise "duplicate or invalid artifact member" if files.key?(entry.full_name) || !entry.file? || entry.size > MAX_BYTES
          files[entry.full_name] = entry.read
        end
      end
    end
    raise "missing artifact members" unless files.keys.sort == %w[rar/rar rar/unrar rar/whatsnew.txt].sort
    heading = files.fetch("rar/whatsnew.txt").lines.find { |line| line.match?(/^\s*Version\s/i) }
    raise "ambiguous artifact release identity" unless heading && heading.strip == "Version #{version}"

    %w[rar/rar rar/unrar].map { |name| minimum_macos(files.fetch(name), arch) }.max
  end

  def self.discover(current, listing, fetcher)
    begin
      candidates, errors = listing_candidates(listing)
    rescue StandardError => e
      return ARCHES.keys.each_with_object({}) { |arch, out| out[arch] = { "architecture" => arch, "status" => "blocked", "reason" => e.message } }
    end

    ARCHES.keys.each_with_object({}) do |arch, out|
      release = nil
      begin
        raise errors.fetch(arch) if errors.key?(arch)
        old = current.fetch(arch)
        version = old.fetch("version")
        sha = old.fetch("sha256")
        url = old.fetch("url")
        raise "invalid current recipe data" unless version.is_a?(String) && version.match?(/\A\d+\.\d+\z/) && sha.is_a?(String) && sha.match?(/\A[0-9a-f]{64}\z/) && url.is_a?(String)
        uri = URI.parse(url)
        filename = uri.path.match(%r{\A/rar/rarmacos-(arm64|arm|x64)-(\d+)\.tar\.gz\z})
        unless uri.is_a?(URI::HTTPS) && uri.host == "www.rarlab.com" && uri.port == 443 && !uri.userinfo && !uri.query && !uri.fragment && filename && ARCHES.fetch(arch).include?(filename[1]) && filename[2] == version.delete(".")
          raise "untrusted current recipe URL"
        end
        release = candidates.fetch(arch).max_by { |item| Gem::Version.new(item.fetch("version")) }
        comparison = Gem::Version.new(release.fetch("version")) <=> Gem::Version.new(version)
        raise "vendor release older than current recipe" if comparison.negative?
        raise "ambiguous equivalent version" if comparison.zero? && release.fetch("version") != version
        raise "current vendor checksum differs from recipe" if comparison.zero? && release.fetch("sha256") != sha
        if comparison.zero? && File.basename(URI.parse(release.fetch("url")).path) != File.basename(uri.path)
          raise "current vendor filename differs from recipe"
        end

        old_min = inspect_archive(fetcher.call(url), sha, version, arch)
        new_min = inspect_archive(fetcher.call(release.fetch("url")), release.fetch("sha256"), release.fetch("version"), arch)
        raise "unsupported macOS minimum increased" if (new_min <=> old_min).positive?
        out[arch] = release.merge("architecture" => arch, "status" => comparison.zero? ? "current" : "verified_update", "minimum_macos" => new_min.join("."))
      rescue StandardError => e
        out[arch] = (release || {}).merge("architecture" => arch, "status" => "blocked", "reason" => e.message)
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    current = JSON.parse($stdin.read)
    result = RarDiscovery.discover(current, RarDiscovery.fetch(RarDiscovery::LISTING), RarDiscovery.method(:fetch))
  rescue StandardError => e
    result = RarDiscovery::ARCHES.keys.each_with_object({}) { |arch, out| out[arch] = { "architecture" => arch, "status" => "blocked", "reason" => e.message } }
  end
  puts JSON.generate(result)
  exit(result.values.any? { |entry| entry.fetch("status") == "blocked" } ? 1 : 0)
end
