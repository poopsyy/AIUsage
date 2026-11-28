# AI Usage

A macOS menu bar app that shows how much of your Claude and Codex subscription limits you have left, when they reset, and what your usage would cost at API prices.

<img src=".github/assets/popover.png" alt="The AI Usage popover with Claude and Codex limits, 7-day usage and Mac stats" width="412">

## What it shows

- **Claude:** 5-hour, weekly and per-model weekly limits, extra usage this month, and free resets with their deadlines.
- **Codex:** 5-hour and weekly limits, and free resets.
- **Usage:** the API-equivalent cost of your tokens for today, the last 7 days or the last 90 days, by model. Counted from the Claude Code and Codex logs on your Mac.
- **This Mac:** CPU, memory and network speed while the popover is open.

It refreshes every 5 minutes, can alert you at 80% and 95% used, and can start at login. There is no account to create: it uses the Claude Code and Codex logins already on your Mac.

## Requirements

- macOS 14 or later, on Apple silicon or Intel.
- [Claude Code](https://code.claude.com/docs/en/setup), [Codex CLI](https://developers.openai.com/codex/cli) or the Codex app, signed in with a subscription. The Claude desktop app alone is not enough, and API-key logins have no limits to show.

## Install

**Homebrew**

```sh
brew tap poopsyy/aiusage https://github.com/poopsyy/ouralabs-AIUsage
brew trust --cask poopsyy/aiusage/ai-usage
brew install --cask ai-usage
```

**Install script**

```sh
curl -fsSL https://github.com/poopsyy/ouralabs-AIUsage/releases/latest/download/install.sh | bash
```

It checks the download's checksum and signature, then installs into `~/Applications` without sudo.

**Download**

Get the zip from [Releases](https://github.com/poopsyy/ouralabs-AIUsage/releases), unzip it and move **AI Usage.app** to Applications.

The app is not notarized by Apple. Homebrew and the install script take care of that. If you downloaded the zip in a browser and macOS blocks the app, run:

```sh
xattr -dr com.apple.quarantine "/Applications/AI Usage.app"
```

Open the app once from Applications. It has no Dock icon; it lives in the menu bar.

## Update

The app tells you when a new version is out.

- Homebrew: `brew upgrade --cask ai-usage`
- Install script: run it again.
- Download: replace the app with the new one.

## Uninstall

If you turned on **Status line backup** or **Launch at login**, turn them off in Settings first, so your Claude Code status line is restored. Then quit the app and delete it, or run `brew uninstall --cask ai-usage`. Its saved data is in `~/Library/Application Support/AI Usage`.

## Privacy

No server, no analytics. The app sends Claude Code's saved login only to Anthropic to read your limits, reads log files on your Mac without uploading them, and checks GitHub once a day for a new version. Claude limits come from an Anthropic endpoint that is not public, so it can change without notice. Details: [PRIVACY.md](PRIVACY.md).

## Build from source

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Not affiliated with Anthropic or OpenAI. Their names and logos belong to them.
