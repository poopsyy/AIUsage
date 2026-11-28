cask "ai-usage" do
  version "0.3.2"
  sha256 "bc14f325f23be19e949814ddb4784ebe0169c88cb66f2574a22bfac1b70e7dd7"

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
