cask "ai-usage" do
  version "0.3.6"
  sha256 "0d807f5501de7e11b40e8103021ea0f16100db021b95573eeaddc9116488685f"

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
