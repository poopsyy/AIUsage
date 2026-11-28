cask "ai-usage" do
  version "0.3.3"
  sha256 "bf2aefb632d27769ea8aa31782c58ebf8fd72351b71d92e0c0134a72253e7f11"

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
