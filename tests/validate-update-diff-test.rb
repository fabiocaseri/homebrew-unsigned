#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class ValidateUpdateDiffTest < Minitest::Test
  SCRIPT = File.expand_path("../scripts/validate-update-diff.rb", __dir__)
  RAR = File.expand_path("../Casks/rar.rb", __dir__)
  ARM_OLD = "68b393c000758d477fde43c955ff7542f12f76f3f5e87cdda923152fc791bd4d"
  INTEL_OLD = "da1fb3c3d7748136c9b369b683d574b372cb1ed049a634a81f85d93918346d8f"
  ARM_NEW = "a" * 64
  INTEL_NEW = "b" * 64

  def setup
    @dir = Dir.mktmpdir("rar-validator-")
    FileUtils.mkdir_p(["#{@dir}/bin", "#{@dir}/Casks", "#{@dir}/Formula"])
    File.write("#{@dir}/bin/git", "#!/bin/sh\n[ \"$1\" = show ] || exit 1\ncat \"$FIXTURE_BASE\"\n")
    File.chmod(0o755, "#{@dir}/bin/git")
    @base = File.read(RAR)
    @current = @base.dup
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def replace_block(arch, old_version, old_sha, new_version, new_sha)
    old = "  on_#{arch} do\n    version \"#{old_version}\"\n    sha256 \"#{old_sha}\"\n"
    new_block = "  on_#{arch} do\n    version \"#{new_version}\"\n    sha256 \"#{new_sha}\"\n"
    raise "missing fixture block" unless @current.include?(old)

    @current = @current.sub(old, new_block)
  end

  def run_validator(*args, recipe: "Casks/rar.rb")
    File.write("#{@dir}/base", @base)
    File.write("#{@dir}/#{recipe}", @current)
    env = { "PATH" => "#{@dir}/bin:#{ENV.fetch('PATH')}", "FIXTURE_BASE" => "#{@dir}/base" }
    Open3.capture3(env, RbConfig.ruby, SCRIPT, *args, chdir: @dir)
  end

  def rar(arm_old, arm_new, arm_sha, intel_old, intel_new, intel_sha)
    run_validator("rar-cask", "Casks/rar.rb", arm_old, arm_new, arm_sha, intel_old, intel_new, intel_sha)
  end

  def assert_result(expected, result)
    out, err, status = result
    assert_equal expected, status.success?, "stdout: #{out}\nstderr: #{err}"
  end

  def test_arm_only_and_intel_only
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    assert_result true, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
    @current = @base.dup
    replace_block("intel", "7.23", INTEL_OLD, "7.30", INTEL_NEW)
    assert_result true, rar("7.23", "7.23", ARM_OLD, "7.23", "7.30", INTEL_NEW)
  end

  def test_both_and_divergent_updates
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    replace_block("intel", "7.23", INTEL_OLD, "7.40", INTEL_NEW)
    assert_result true, rar("7.23", "7.30", ARM_NEW, "7.23", "7.40", INTEL_NEW)
    @base = @current.dup
    replace_block("arm", "7.30", ARM_NEW, "7.40", "c" * 64)
    assert_result true, rar("7.30", "7.40", "c" * 64, "7.40", "7.40", INTEL_NEW)
  end

  def test_inverse_divergence_and_convergence
    replace_block("intel", "7.23", INTEL_OLD, "7.30", INTEL_NEW)
    @base = @current.dup
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    assert_result true, rar("7.23", "7.30", ARM_NEW, "7.30", "7.30", INTEL_NEW)
    @base = @current.dup
    replace_block("intel", "7.30", INTEL_NEW, "7.40", "c" * 64)
    assert_result true, rar("7.30", "7.30", ARM_NEW, "7.30", "7.40", "c" * 64)
  end

  def test_rejects_downgrade_and_version_alias
    replace_block("arm", "7.23", ARM_OLD, "7.22", ARM_NEW)
    assert_result false, rar("7.23", "7.22", ARM_NEW, "7.23", "7.23", INTEL_OLD)
    assert_result false, rar("7.23", "7.23.0", ARM_NEW, "7.23", "7.23", INTEL_OLD)
  end

  def test_rejects_wrong_architecture_and_unexpected_fields
    replace_block("intel", "7.23", INTEL_OLD, "7.30", INTEL_NEW)
    assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
    @current = @base.dup
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    @current << "# unexpected\n"
    assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
  end

  def test_rejects_url_architecture_and_stanza_changes
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    updated = @current.dup
    [
      ["https://www.rarlab.com/rar/", "https://example.com/"],
      ['"arm64"', '"x64"'],
      ["  on_intel do", "  on_arm do"],
      ['  name "RAR Archiver"', '  name "Changed"'],
    ].each do |old, replacement|
      @current = updated.sub(old, replacement)
      refute_equal updated, @current
      assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
    end
  end

  def test_rejects_invalid_unchanged_or_unexpected_checksums
    replace_block("arm", "7.23", ARM_OLD, "7.30", ARM_NEW)
    assert_result false, rar("7.23", "7.30", "z" * 64, "7.23", "7.23", INTEL_OLD)
    assert_result false, rar("7.23", "7.30", ARM_OLD, "7.23", "7.23", INTEL_OLD)
    assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_NEW)
    assert_result false, rar("7.23", "7.30", INTEL_NEW, "7.23", "7.23", INTEL_OLD)
  end

  def test_rejects_ambiguous_stanzas_and_no_update
    assert_result false, rar("7.23", "7.23", ARM_OLD, "7.23", "7.23", INTEL_OLD)
    @base += "  on_arm do\n    version \"7.23\"\n    sha256 \"#{ARM_OLD}\"\n  end\n"
    assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
    @base = File.read(RAR) + "  on_arm do\n  end\n"
    assert_result false, rar("7.23", "7.30", ARM_NEW, "7.23", "7.23", INTEL_OLD)
  end

  def test_existing_cask_and_formula_contract
    @base = "cask \"sample\" do\n  version \"1.0\"\n  sha256 \"#{ARM_OLD}\"\nend\n"
    @current = @base.sub("1.0", "1.1").sub(ARM_OLD, ARM_NEW)
    assert_result true, run_validator("cask", "Casks/sample.rb", "1.0", "1.1", recipe: "Casks/sample.rb")
    assert_result false, run_validator("formula", "Formula/sample.rb", "1.0", "1.1", recipe: "Formula/sample.rb")
  end

  def test_existing_package_update_semantics
    { "exifcleaner" => ["4.8.0", "4.8.1"], "imhex" => ["1.38.1", "1.38.2"],
      "qbittorrent@lt20" => ["5.2.3", "5.2.4"] }.each do |name, (old_version, new_version)|
      recipe = "Casks/#{name}.rb"
      @base = File.read(File.expand_path("../#{recipe}", __dir__))
      @current = @base.gsub(/(version "#{Regexp.escape(old_version)}"\n\s*sha256[^\n]*\n(?:\s+intel:[^\n]*\n)?)/) do |stanza|
        stanza.sub(old_version, new_version).gsub(/[0-9a-f]{64}/) { |sha| sha.tr("0-9a-f", "1-9a-f0") }
      end
      assert_result true, run_validator("cask", recipe, old_version, new_version, recipe: recipe)
      @current << "# unexpected\n"
      assert_result false, run_validator("cask", recipe, old_version, new_version, recipe: recipe)
    end
  end
end
