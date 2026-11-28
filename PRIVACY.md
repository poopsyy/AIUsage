# Privacy

AI Usage has no server, no analytics and no crash reporting. Nothing is sent to the project. This page covers the app only, not Claude Code, Codex, your browser, macOS, Anthropic or GitHub, which have their own policies.

## What the app reads and sends

The app never sends a chat message and never reads your conversations.

- **Claude Code's saved login.** The app runs `/usr/bin/security` to read the "Claude Code-credentials" item in your Keychain, only for Claude Code's default settings folder and a claude.ai login. It keeps the token in memory, never writes it to disk or a log, and sends it only to `https://api.anthropic.com/api/oauth/usage`, to get your limits and free resets. Requests carry no cookies, are not cached and are never redirected. If the login is missing, expired or refused, the app asks Claude Code itself for the limits, with no prompt sent. Claude Code renews its own login when it runs.
- **Claude Code commands.** The app runs `claude auth status` to see who is signed in, and `claude --version` once per installed build for the request's user agent.
- **Codex:** it starts the Codex tool's local app server and asks for your account id, plan and rate limits. It does not create a thread or a turn.
- **Log files, for tokens and cost.** The app reads Claude Code's logs in `~/.claude/projects` and Codex's in `~/.codex/sessions` and `~/.codex/archived_sessions` (or the folders named by `CLAUDE_CONFIG_DIR` and `CODEX_HOME`), including compressed `.zst` logs. It takes the time, model name, session id and token counts of each request, and prices them with a table built into the app. It does not keep message text. It keeps these counts for 90 days, also after a log is deleted, then drops them. Nothing from the logs leaves your Mac.
- **Whole-Mac numbers.** CPU, memory and network speed come from macOS and are measured only while the popover is open. Nothing is saved.
- **Update check.** Once a day the app asks GitHub for the latest release (`https://api.github.com/repos/poopsyy/AIUsage/releases/latest`). The request carries no login and no personal data, though GitHub sees your IP address. Turn it off in Settings with **Check for updates**. Any error is ignored.
- **Status line backup (optional, off by default).** Adds a status-line command to Claude Code's `settings.json`. Claude Code then passes its status-line data to a small helper that saves the 5-hour and weekly limits. If you already had a status line, the helper keeps running it. If you had none, Claude Code shows a short line such as "Session: 58% used · Weekly: 31% used". The app uses a saved status-line reading only when the other sources fail. Before changing the file, the app saves a backup. Turning the option off puts your old status line back, and refuses to do so if you edited the line after setup. Turning it on or off affects new Claude Code sessions; restart open ones.

The app does not read browser cookies, passwords, Codex's login files or any other Keychain item. **Sign in** runs the tool's own login (`claude auth login`, or Codex's ChatGPT login) and opens your browser. The tool handles the login and its tokens.

## What it stores

In `~/Library/Application Support/AI Usage/`:

| File | What it is |
| --- | --- |
| `quota-claude.json`, `quota-codex.json` | Last reading and a hashed account id |
| `alerts-<id>.json` | Which low-limit alerts were already sent, per account |
| `usage-history-cache.json` | Token counts per request from logs changed since yesterday, with each file's path, size and modified time, so each log is read once |
| `usage-history-archive.json` | The same for older logs up to 90 days, including logs deleted since. Delete it to forget them |
| `ClaudeProbe/` | Working folder for Claude Code commands. Claude Code may leave its own metadata here |
| `claude-probe.json` | Last full Claude reading and hashed account id |
| `claude-scope.json` | Hashed account id and when it was first seen (status line backup only) |
| `claude.json`, `claude.lock` | Last status-line reading and its lock (status line backup only) |
| `claude-statusline` | Copy of the status-line helper (status line backup only) |
| `claude-integration.json` | Setup record and your previous status line (status line backup only) |
| `claude-settings-backup-*.json` | Backup of your Claude settings, one each time you turn the status line backup on |

The folder is readable only by you. A saved reading is shown only after the tool confirms it is the same account. Alert records older than 35 days are dropped the next time an alert is sent. Turning the status line backup off removes only `claude-integration.json`; the other files stay until you delete the folder. There is no usage history beyond today's totals.

macOS preferences store the executable paths you chose, which tools have **Check limits** turned off, the appearance and alert settings, the update check setting and when it last ran, and the newest version found. macOS stores the launch-at-login and notification permissions.

**The settings backup can contain private values from your Claude settings.** Keep it, do not post it, and never attach the data folder to an issue.

Notifications show the tool name, the limit name and the percent used. They can appear on screen depending on your macOS settings.

## Turn off and delete

Turning off **Check limits** stops the checks and alerts for one tool, hides its reading, and leaves the tool signed in.

To remove everything: turn off the status line backup (this restores your status line), turn off launch at login, quit, delete the app and the data folder. Optionally delete the preferences for `io.github.poopsyy.ai-usage` (and `dev.local.ai-usage-widget`, used by version 0.1.0). Removing the app does not remove or sign out Claude Code or Codex. See [Uninstall](README.md#uninstall).
