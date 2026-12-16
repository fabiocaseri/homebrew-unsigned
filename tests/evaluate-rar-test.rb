#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "json"
require "open3"

class EvaluateRarTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "scripts/evaluate-rar.rb")
  RECIPE = File.join(ROOT, "Casks/rar.rb")

  def test_homebrew_evaluates_current_and_candidate_architectures
    Dir.mktmpdir("rar-evaluate-") do |dir|
      env = { "XDG_CONFIG_HOME" => "#{dir}/config", "HOMEBREW_CACHE" => "#{dir}/cache",
              "HOMEBREW_DEVELOPER" => "1", "HOMEBREW_NO_AUTO_UPDATE" => "1",
              "HOMEBREW_NO_ANALYTICS" => "1", "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
      output, error, status = Open3.capture3(env, "brew", "ruby", SCRIPT, RECIPE)
      assert status.success?, error
      current = JSON.parse(output)
      assert_equal "7.23", current.fetch("arm").fetch("version")
      assert_equal "7.23", current.fetch("intel").fetch("version")
      assert_equal "68b393c000758d477fde43c955ff7542f12f76f3f5e87cdda923152fc791bd4d", current.fetch("arm").fetch("sha256")
      assert_equal "da1fb3c3d7748136c9b369b683d574b372cb1ed049a634a81f85d93918346d8f", current.fetch("intel").fetch("sha256")
      assert_equal "https://www.rarlab.com/rar/rarmacos-arm-723.tar.gz", current.fetch("arm").fetch("url")
      assert_equal "https://www.rarlab.com/rar/rarmacos-x64-723.tar.gz", current.fetch("intel").fetch("url")

      [["7.23", "7.23"], ["7.30", "7.23"], ["7.23", "7.30"],
       ["7.30", "7.30"], ["7.30", "7.40"]].each do |arm, intel|
        candidate = { "arm" => { "status" => arm == "7.23" ? "current" : "verified_update", "version" => arm, "sha256" => "a" * 64 },
                      "intel" => { "status" => intel == "7.23" ? "current" : "verified_update", "version" => intel, "sha256" => "b" * 64 } }
        path = File.join(dir, "candidate.json")
        File.write(path, JSON.generate(candidate))
        result, diagnostic, exit_status = Open3.capture3(env, "brew", "ruby", SCRIPT, RECIPE, path)
        assert exit_status.success?, diagnostic
        evaluated = JSON.parse(result)
        assert_equal arm, evaluated.fetch("arm").fetch("version")
        assert_equal intel, evaluated.fetch("intel").fetch("version")
        assert_equal "a" * 64, evaluated.fetch("arm").fetch("sha256")
        assert_equal "b" * 64, evaluated.fetch("intel").fetch("sha256")
        arm_prefix = arm == "7.23" ? "arm" : "arm64"
        assert_match(/rarmacos-#{arm_prefix}-#{arm.delete('.')}\.tar\.gz\z/, evaluated.fetch("arm").fetch("url"))
        assert_match(/rarmacos-x64-#{intel.delete('.')}\.tar\.gz\z/, evaluated.fetch("intel").fetch("url"))
      end

      File.write(File.join(dir, "blocked.json"), JSON.generate("arm" => { "status" => "blocked" }))
      _, _, blocked = Open3.capture3(env, "brew", "ruby", SCRIPT, RECIPE, File.join(dir, "blocked.json"))
      refute blocked.success?
    end
  end

  def test_divergence_and_convergence_from_existing_architecture_versions
    Dir.mktmpdir("rar-evaluate-convergence-") do |dir|
      env = { "XDG_CONFIG_HOME" => "#{dir}/config", "HOMEBREW_CACHE" => "#{dir}/cache",
              "HOMEBREW_DEVELOPER" => "1", "HOMEBREW_NO_AUTO_UPDATE" => "1",
              "HOMEBREW_NO_ANALYTICS" => "1", "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
      recipe = File.read(RECIPE)
      %w[arm intel].each do |ahead|
        divergent = recipe.sub("  on_#{ahead} do\n    version \"7.23\"", "  on_#{ahead} do\n    version \"7.30\"")
        File.write("#{dir}/rar.rb", divergent)
        candidates = %w[arm intel].to_h do |arch|
          [arch, { "status" => arch == ahead ? "current" : "verified_update", "version" => "7.30", "sha256" => arch == "arm" ? "a" * 64 : "b" * 64 }]
        end
        File.write("#{dir}/candidates.json", JSON.generate(candidates))
        output, error, status = Open3.capture3(env, "brew", "ruby", SCRIPT, "#{dir}/rar.rb", "#{dir}/candidates.json")
        assert status.success?, error
        result = JSON.parse(output)
        assert_equal({ "version" => "7.30", "url" => "https://www.rarlab.com/rar/rarmacos-arm64-730.tar.gz", "sha256" => "a" * 64 }, result.fetch("arm"))
        assert_equal({ "version" => "7.30", "url" => "https://www.rarlab.com/rar/rarmacos-x64-730.tar.gz", "sha256" => "b" * 64 }, result.fetch("intel"))
      end
    end
  end
end
