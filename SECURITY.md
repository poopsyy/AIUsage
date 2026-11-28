# Security

## Report a vulnerability

Please don't post tokens, Claude or Codex settings, account data or exploit details in a public issue. Use **Security → Report a vulnerability** on the [repository](https://github.com/poopsyy/ouralabs-AIUsage/security) if it is available. If it isn't, open an issue that asks for a private way to report, without any details.

Include the version, what an attacker could do, and steps to reproduce with made-up data. Fixes go into the latest release and `main`.

## What the app trusts

- **Claude Code and Codex handle your login.** The app does not read Codex's login files or browser cookies. For Claude it reads Claude Code's saved login from the Keychain with `/usr/bin/security`, keeps it in memory, and sends it only to `api.anthropic.com`. See [Privacy](PRIVACY.md).
- **The app runs the tools it finds.** Without a custom path, it runs the first `claude` or `codex` on your `PATH`, then in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` and `~/.cargo/bin` (and the Codex app). A path set in Settings is trusted the same way.
- **The status line backup edits one file.** When turned on, the app rewrites Claude Code's `settings.json`, changing only the `statusLine` value (keys get re-sorted), and keeps a backup. Turning it off restores the old entry, and refuses if you edited it since. The backup can hold private values, so keep it private.
- **Builds are ad-hoc signed and not notarized.** The SHA-256 file checks that a download is intact. It does not prove who built it.

## For contributors

Use made-up data in tests. Don't run untrusted pull request code with repository secrets.
