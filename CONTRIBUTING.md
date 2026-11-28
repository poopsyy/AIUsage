# Contributing

Bug fixes, doc fixes and small, focused pull requests are welcome. Follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security problems as described in [Security](SECURITY.md).

## Set up

You need macOS 14 or later, Swift 6 or later, Apple's Command Line Tools (`xcode-select --install`) and Python 3. Full Xcode is optional.

```sh
git clone https://github.com/poopsyy/ouralabs-AIUsage.git
cd ouralabs-AIUsage
bash scripts/test.sh
bash scripts/build-app.sh
open "dist/AI Usage.app"
```

`bash scripts/build-app.sh debug` builds faster, for this Mac's chip only. The default build is a universal app for Apple silicon and Intel.

To see the window with made-up data and no provider checks:

```sh
open -n "dist/AI Usage.app" --args --preview
```

Use `scripts/test.sh`, not `swift test`. It builds, runs the Swift checks, then the Python tests. The tests use fake provider tools, so you don't need to be signed in to anything.

## Code layout

- `Sources/UsageCore`: reading Claude and Codex limits, token counts and cost from local logs, Mac stats, the update check, alerts, saved files.
- `Sources/AIUsage`: the menu bar app (SwiftUI and AppKit).
- `Sources/UsageBridge`: the helper that Claude Code's status line calls.
- `scripts/`: build, packaging, installer and Homebrew cask scripts.

## Before you open a pull request

```sh
bash scripts/test.sh
bash scripts/build-app.sh
git diff --check
```

- Add a test when behavior changes. Update the docs and the changelog when users would notice.
- Use made-up data in tests and screenshots. Never commit tokens, account data, personal paths, Claude settings backups or real usage numbers.
- In the pull request, say what was wrong, what changed and what you ran. Keep it to one change.
- Bugs and ideas go to [Issues](https://github.com/poopsyy/ouralabs-AIUsage/issues). Include versions and steps, and leave out private data.

## Model prices

`Sources/UsageCore/Resources/model-prices.json` is a price table trimmed from LiteLLM's public list. It is built into the app, which never downloads prices. To refresh it, run `python3 scripts/update-prices.py`, review the diff and commit it. A model whose sources disagree on price is left out on purpose.

## Releases

1. Set `CFBundleShortVersionString` in `Resources/Info.plist`. The build number follows it.
2. `bash scripts/package-release.sh` builds the universal zip and its SHA-256 file in `dist/`. The version argument, if given, must match `Info.plist`.
3. Pushing a tag like `v0.2.0` runs the tests on Apple silicon and Intel, builds one universal app and creates a **draft** GitHub release with the zip, the checksum and `install.sh`. Read the assets and notes, then publish.
4. Publishing a release (not a prerelease) runs `.github/workflows/cask.yml`. It rebuilds `Casks/ai-usage.rb` from the published zip and commits it to `main`. Don't edit the cask by hand. To preview it: `python3 scripts/generate-cask.py X.Y.Z dist`.

The curl installer and the Homebrew cask only work once a release is published. Builds are ad-hoc signed and not notarized, and the release notes should say so. Don't commit app bundles or archives.

Contributions are released under the [MIT license](LICENSE).
