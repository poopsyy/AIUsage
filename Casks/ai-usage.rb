cask "ai-usage" do
  version "0.3.1"
  sha256 "d2aee27ead8ea154b1acdd273164f042603181606beb341ae29e61e4ba3b4c9e"

  url "https://github.com/poopsyy/ouralabs-AIUsage/releases/download/v#{version}/AI-Usage-#{version}-macos-universal.zip"
  name "AI Usage"
  desc "Menu bar monitor for Claude and Codex subscription allowances"
  homepage "https://github.com/poopsyy/ouralabs-AIUsage"

  depends_on macos: :sonoma

  app "AI Usage.app"

  caveats <<~EOS
    Early builds are ad-hoc signed and not notarized by Apple.
    See https://github.com/poopsyy/ouralabs-AIUsage#installation
    Provider tools (Codex CLI and/or Claude Code) must be installed separately.
  EOS
end
