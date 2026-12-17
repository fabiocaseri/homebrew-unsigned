cask "rar" do
  on_arm do
    version "7.23"
    sha256 "68b393c000758d477fde43c955ff7542f12f76f3f5e87cdda923152fc791bd4d"

    arm = if version.to_s == "7.23"
      "arm"
    else
      "arm64"
    end
    url "https://www.rarlab.com/rar/rarmacos-#{arm}-#{version.no_dots}.tar.gz"
  end
  on_intel do
    version "7.23"
    sha256 "da1fb3c3d7748136c9b369b683d574b372cb1ed049a634a81f85d93918346d8f"

    url "https://www.rarlab.com/rar/rarmacos-x64-#{version.no_dots}.tar.gz"
  end

  name "RAR Archiver"
  desc "Archive manager for data compression and backups"
  homepage "https://www.rarlab.com/"

  livecheck do
    url "https://www.rarlab.com/download.htm"
    regex(/>\s*RAR\s+for\s+macOS.*?v?(\d+(:?\.\d+)+)\s*</i)
  end

  # Upstream Homebrew status:
  # disable! date: "2026-09-01", because: :fails_gatekeeper_check

  depends_on :macos

  binary "rar/rar"
  binary "rar/unrar"
  artifact "rar/default.sfx", target: "#{HOMEBREW_PREFIX}/lib/default.sfx"
  artifact "rar/rarfiles.lst", target: "#{HOMEBREW_PREFIX}/etc/rarfiles.lst"

  postflight_steps do
    run "/usr/bin/xattr",
        args:         [
          "-d",
          "com.apple.quarantine",
          "{{staged_path}}/rar/rar",
          "{{staged_path}}/rar/unrar",
        ],
        must_succeed: false
  end

  zap :not_required
end
