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
      assert_match(/rarmacos-arm-723\.tar\.gz\z/, current.fetch("arm").fetch("url"))
      assert_match(/rarmacos-x64-723\.tar\.gz\z/, current.fetch("intel").fetch("url"))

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
end
