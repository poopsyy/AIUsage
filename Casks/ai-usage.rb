cask "ai-usage" do
  version "0.3.7"
  sha256 "af9b92a08b01ed90e76fed9fb7d9b5d72e4530a4cc7535cc52de8dc31f9d5cc2"

  url "https://github.com/poopsyy/AIUsage/releases/download/v#{version}/AI-Usage-#{version}-macos-universal.zip"
  name "AI Usage"
  desc "Menu bar monitor for Claude and Codex subscription allowances"
  homepage "https://github.com/poopsyy/AIUsage"

  depends_on macos: :sonoma

  app "AI Usage.app"

  caveats <<~EOS
    Early builds are ad-hoc signed and not notarized by Apple.
    See https://github.com/poopsyy/AIUsage#installation
    Provider tools (Codex CLI and/or Claude Code) must be installed separately.
  EOS
end
