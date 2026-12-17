#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "digest"
require "json"
require "yaml"
require "open3"

class RarWorkflowTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  ARM_SHA = "68b393c000758d477fde43c955ff7542f12f76f3f5e87cdda923152fc791bd4d"
  INTEL_SHA = "da1fb3c3d7748136c9b369b683d574b372cb1ed049a634a81f85d93918346d8f"

  def test_check_step_with_offline_candidates
    workflow = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/update.yml")))
    step = workflow.fetch("jobs").fetch("update").fetch("steps").find { |item| item["name"] == "Check latest version" }
    Dir.mktmpdir("rar-workflow-") do |dir|
      FileUtils.mkdir_p(["#{dir}/bin", "#{dir}/tap/Casks", "#{dir}/cache", "#{dir}/config"])
      recipe = File.read(File.join(ROOT, "Casks/rar.rb"))
      old_arm = Digest::SHA256.hexdigest("arm-7.23")
      old_intel = Digest::SHA256.hexdigest("intel-7.23")
      recipe = recipe.sub(ARM_SHA, old_arm).sub(INTEL_SHA, old_intel)
      File.write("#{dir}/tap/Casks/rar.rb", recipe)
      File.write("#{dir}/step.sh", step.fetch("run"))
      brew = `which brew`.strip
      File.write("#{dir}/bin/brew", "#!/bin/bash\nif [[ \"$1\" == --repository ]]; then printf '%s\\n' \"$TEST_TAP\"; else exec \"$REAL_BREW\" \"$@\"; fi\n")
      File.write("#{dir}/bin/ruby", <<~SH)
        #!/bin/bash
        if [[ "$1" == scripts/discover-rar.rb ]]; then
          cat "$TEST_CANDIDATES"
          exit "$TEST_DISCOVERY_STATUS"
        fi
        if [[ "$1" == scripts/check-rar-candidates.rb ]]; then
          exec "$REAL_RUBY" -r "$TEST_FETCH_STUB" "$@"
        fi
        exec "$REAL_RUBY" "$@"
      SH
      FileUtils.chmod(0o755, ["#{dir}/bin/brew", "#{dir}/bin/ruby"])
      File.write("#{dir}/fetch-stub.rb", <<~RUBY)
        require #{File.join(ROOT, 'scripts/discover-rar.rb').inspect}
        module RarDiscovery
          def self.fetch(url, redirects = 0)
            JSON.parse(File.read(ENV.fetch("TEST_ARTIFACTS"))).fetch(url)
          end
        end
      RUBY
      env = { "PATH" => "#{dir}/bin:#{ENV.fetch('PATH')}", "REAL_BREW" => brew, "REAL_RUBY" => RbConfig.ruby,
              "TEST_TAP" => "#{dir}/tap", "TEST_CANDIDATES" => "#{dir}/candidates.json",
              "TEST_ARTIFACTS" => "#{dir}/artifacts.json", "TEST_FETCH_STUB" => "#{dir}/fetch-stub.rb",
              "RUNNER_TEMP" => dir, "GITHUB_OUTPUT" => "#{dir}/output", "PACKAGE_NAME" => "rar", "PACKAGE_TYPE" => "cask",
              "XDG_CONFIG_HOME" => "#{dir}/config", "HOMEBREW_CACHE" => "#{dir}/cache", "HOMEBREW_DEVELOPER" => "1",
              "HOMEBREW_NO_AUTO_UPDATE" => "1", "HOMEBREW_NO_ANALYTICS" => "1", "HOMEBREW_NO_INSTALL_FROM_API" => "1" }

      [["7.23", "7.23"], ["7.30", "7.23"], ["7.23", "7.30"],
       ["7.30", "7.30"], ["7.30", "7.40"]].each do |arm, intel|
        artifacts = {}
        candidates = {}
        { "arm" => arm, "intel" => intel }.each do |arch, version|
          prefix = arch == "intel" ? "x64" : (version == "7.23" ? "arm" : "arm64")
          filename = "rarmacos-#{prefix}-#{version.delete('.')}.tar.gz"
          data = "#{arch}-#{version}"
          recipe_url = "https://www.rarlab.com/rar/#{filename}"
          artifacts[recipe_url] = data
          candidates[arch] = { "architecture" => arch, "version" => version, "sha256" => Digest::SHA256.hexdigest(data),
                               "url" => "https://www.win-rar.com/fileadmin/winrar-versions/#{filename}",
                               "status" => version == "7.23" ? "current" : "verified_update" }
        end
        File.write("#{dir}/candidates.json", JSON.generate(candidates))
        File.write("#{dir}/artifacts.json", JSON.generate(artifacts))
        File.write("#{dir}/output", "")
        output, error, status = Open3.capture3(env.merge("TEST_DISCOVERY_STATUS" => "0"), "bash", "-e", "-o", "pipefail", "#{dir}/step.sh", chdir: ROOT)
        assert status.success?, "#{output}\n#{error}"
        result = File.read("#{dir}/output")
        assert_includes result, "arm_latest=#{arm}\n"
        assert_includes result, "intel_latest=#{intel}\n"
        assert_includes result, "outdated=#{arm != '7.23' || intel != '7.23'}\n"
        assert_equal recipe, File.read("#{dir}/tap/Casks/rar.rb")
      end

      File.write("#{dir}/candidates.json", '{"arm":{"status":"blocked"}}')
      _, _, status = Open3.capture3(env.merge("TEST_DISCOVERY_STATUS" => "1"), "bash", "-e", "-o", "pipefail", "#{dir}/step.sh", chdir: ROOT)
      refute status.success?
      assert_equal recipe, File.read("#{dir}/tap/Casks/rar.rb")
    end
  end

  def test_prepare_step_passes_only_changed_architecture_flags
    workflow = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/update.yml")))
    step = workflow.fetch("jobs").fetch("update").fetch("steps").find { |item| item["name"] == "Prepare update" }
    Dir.mktmpdir("rar-prepare-") do |dir|
      FileUtils.mkdir_p(["#{dir}/bin", "#{dir}/tap/Casks", "#{dir}/workspace/Casks"])
      File.write("#{dir}/tap/Casks/rar.rb", "synthetic recipe\n")
      File.write("#{dir}/step.sh", step.fetch("run"))
      File.write("#{dir}/bin/brew", <<~SH)
        #!/bin/bash
        if [[ "$1" == --repository ]]; then printf '%s\\n' "$TEST_TAP"; exit 0; fi
        if [[ "$1" == bump-cask-pr ]]; then printf '%s\\n' "$@" > "$TEST_ARGS"; exit 0; fi
        exit 1
      SH
      File.write("#{dir}/bin/git", <<~SH)
        #!/bin/bash
        if [[ "$1" == diff && "$2" == --name-only ]]; then echo Casks/rar.rb; exit 0; fi
        if [[ "$1" == diff && "$2" == --quiet ]]; then exit 1; fi
        if [[ "$1" == diff ]]; then exit 0; fi
        exit 1
      SH
      FileUtils.chmod(0o755, ["#{dir}/bin/brew", "#{dir}/bin/git"])
      env = { "PATH" => "#{dir}/bin:#{ENV.fetch('PATH')}", "TEST_TAP" => "#{dir}/tap", "TEST_ARGS" => "#{dir}/args",
              "GITHUB_WORKSPACE" => "#{dir}/workspace", "PACKAGE_NAME" => "rar", "PACKAGE_TYPE" => "cask",
              "LATEST" => "unused", "ARM_LATEST" => "7.30", "INTEL_LATEST" => "7.40" }
      [["verified_update", "current", ["--version-arm=7.30"]],
       ["current", "verified_update", ["--version-intel=7.40"]],
       ["verified_update", "verified_update", ["--version-arm=7.30", "--version-intel=7.40"]]].each do |arm, intel, expected|
        _, error, status = Open3.capture3(env.merge("ARM_STATUS" => arm, "INTEL_STATUS" => intel), "bash", "-e", "-o", "pipefail", "#{dir}/step.sh", chdir: ROOT)
        assert status.success?, error
        args = File.readlines("#{dir}/args", chomp: true)
        assert_equal ["bump-cask-pr", "--write-only", *expected, "local/unsigned/rar"], args
      end
    end
  end

  def test_validate_step_passes_both_architecture_values
    workflow = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/update.yml")))
    step = workflow.fetch("jobs").fetch("update").fetch("steps").find { |item| item["name"] == "Validate automatic update diff" }
    Dir.mktmpdir("rar-validate-") do |dir|
      FileUtils.mkdir_p("#{dir}/bin")
      File.write("#{dir}/step.sh", step.fetch("run"))
      File.write("#{dir}/bin/ruby", "#!/bin/bash\nprintf '%s\\n' \"$@\" > \"$TEST_ARGS\"\n")
      File.chmod(0o755, "#{dir}/bin/ruby")
      env = { "PATH" => "#{dir}/bin:#{ENV.fetch('PATH')}", "TEST_ARGS" => "#{dir}/args",
              "PACKAGE_NAME" => "rar", "PACKAGE_TYPE" => "cask", "CURRENT" => "unused", "LATEST" => "unused",
              "ARM_CURRENT" => "7.23", "ARM_LATEST" => "7.30", "ARM_SHA" => "a" * 64,
              "INTEL_CURRENT" => "7.23", "INTEL_LATEST" => "7.40", "INTEL_SHA" => "b" * 64 }
      _, error, status = Open3.capture3(env, "bash", "-e", "-o", "pipefail", "#{dir}/step.sh", chdir: ROOT)
      assert status.success?, error
      assert_equal ["scripts/validate-update-diff.rb", "rar-cask", "Casks/rar.rb", "7.23", "7.30", "a" * 64,
                    "7.23", "7.40", "b" * 64], File.readlines("#{dir}/args", chomp: true)
    end
  end
end
