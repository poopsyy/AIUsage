cask "ai-usage" do
  version "0.3.5"
  sha256 "128c75a641fc8b4be8961e6ee898b0deb54e55193ceb32c5bc105410422cbee3"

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
