# Changelog

## 0.3.7 - 2026-12-22

### Changed

- Prices for Claude Opus 5.6 and Claude Sonnet 5.6, which showed without a cost.

## 0.3.6 - 2026-12-19

### Fixed

- Memory no longer grows the longer the app runs. One copy reached 337 MB after 18 days; it now stays flat.
- The top of the popover stays under the menu bar when its height changes, such as when switching between Today, 7 days and 90 days. Only the bottom moves.

### Changed

- Prices for new models, including gpt-6.3-astra, and updated prices for gpt-5.6 and Gemini 4 Argon.

## 0.3.5 - 2026-12-01

### Fixed

- The top of the popover stays put again when its height changes, as in 0.3.3. Only the bottom grows or shrinks.

## 0.3.4 - 2026-11-28

### Fixed

- Switching between Today, 7 days and 90 days no longer moves the top of the popover. It stays under the menu bar and only the bottom grows or shrinks.

## 0.3.3 - 2026-11-28

### Changed

- Settings has a simpler layout. **Check limits** replaces the Pause button, program locations are set with **Choose…** and **Reset** instead of a text field and Save button, and **Open Data Folder** and **Quit AI Usage** sit together at the bottom.

### Fixed

- Switching between Today, 7 days and 90 days no longer flashes white when the popover changes height, and the first load of a period keeps the last numbers on screen instead of a shorter loading row.
- Models after the top five are shown together in an "Other" row, so the rows add up to the total.
- Costs below one cent read "<$0.01", and models with no public price show "–" with a tooltip, instead of "under $0.01" and "no price".

## 0.3.2 - 2026-11-28

### Changed

- The repository is now `github.com/poopsyy/AIUsage`. Old links, the Homebrew tap and the update check in earlier versions redirect to it.

### Fixed

- The installer's and Homebrew's "Setup" link opens the README's Installation section again.

## 0.3.1 - 2026-11-28

### Added

- Switch the usage section between Today, 7 days and 90 days. The app remembers the choice.
- The 90 days keep the token counts of logs that Claude Code or Codex delete sooner. Counts older than 90 days are dropped, which caps memory and disk use.

### Fixed

- Codex chats you archived are counted. Their logs move to `~/.codex/archived_sessions`, which the app did not read.
- Large totals read "$5,950" and "13B" instead of "$5950" and "13000M".
- Memory no longer grows by about 1.6 MB on each usage refresh.

## 0.3.0 - 2026-11-27

### Added

- A new one-page popover with Light and Dark Mode. It uses glass on macOS 26 and the standard frosted look on macOS 14 and 15.
- Claude limits: 5-hour, weekly and per-model weekly, extra usage spend this month, and free resets with their deadlines. Codex shows its limits and free resets too.
- Today's API-equivalent cost, with the top models and what each cost, counted from Claude Code and Codex log files on your Mac, including compressed Codex logs.
- CPU, memory and network speed for the whole Mac, measured only while the popover is open.
- When Claude Code or Codex is signed out, the popover shows the command to run, with a Copy button.
- Once a day the app checks GitHub for a newer version and shows "Version X available" with a link. Turn it off in Settings with **Check for updates**.
- A new app icon.

### Changed

- Claude limits are read from Anthropic's usage endpoint with Claude Code's saved login. If that fails, the app asks Claude Code for the limits, then falls back to the status line reading.
- **Faster updates during Claude Code sessions** is now **Status line backup**, used only when the other sources fail.
- The menu bar shows the icon only, with no percentage.
- Text in the app is shorter.

### Removed

- The background Claude Code session that typed `/usage` and read the screen.

### Fixed

- A tool's reading is no longer shown under another account after you switch accounts.
- The popover says why a check failed.

## 0.2.0 - 2026-10-24

### Added

- Optional **Faster updates during Claude Code sessions**: uses the usage Claude Code reports to its status line, with exact reset times, and falls back to the `/usage` check otherwise. It replaces **Restore previous status line**; turning it off restores your previous status line.

### Changed

- Removed **Forget experimental connection**: it deleted a Keychain item that no released version created.
- Settings and docs no longer describe Claude support as unverified; it has been checked against Claude Code 2.1.309.
- The bundle ID is now `io.github.poopsyy.ai-usage` instead of the placeholder `dev.local.ai-usage-widget`. Executable paths and pause states carry over; macOS asks for notification permission again if alerts were on, and launch at login must be turned on again.
- Homebrew installs from this repository instead of the separate `poopsyy/tap`, which is retired. (The repository was renamed later; the tap command is now `brew tap poopsyy/aiusage https://github.com/poopsyy/AIUsage`.)
- Releases ship one universal app for Apple silicon and Intel. The installer and Homebrew cask use it, and the installer still installs per-architecture archives of older releases.

### Fixed

- Homebrew cask generation uses the current macOS minimum-version syntax.
- Claude reset times are read from Claude Code's `/usage` labels, so Claude countdowns and low-allowance alerts work.
- Low-allowance alerts no longer repeat when a reset time is reported with slightly different precision.
- Claude checks replay terminal output incrementally instead of re-rendering the full transcript every 50 ms, greatly reducing CPU use.
- Claude checks wait briefly for the weekly row instead of saving a partial reading, and no longer mistake tips that mention `/login` for a signed-out account.
- Agent output written just before the process exits is no longer dropped.
- Connected refreshes skip the separate sign-in check, and Claude Code's option check runs once per installed version: Codex now starts one agent process per refresh and Claude three instead of five.
- Claude sign-in checks allow for slow cold starts, Codex sign-out detection no longer matches unrelated errors, and resuming during a rate-limit cooldown explains the wait.
- The app wakes every 30 seconds instead of every 5 and checks alerts only when a reading changes, reducing idle energy use.

## 0.1.0 - 2026-10-23

### Added

- Native menu bar display for Claude and Codex subscription allowance and reset times.
- Automatic provider discovery, official-agent sign-in, manual refresh, and pause/resume.
- Experimental Claude Code usage checks and Codex app-server integration.
- Stale-reading indicators, optional low-allowance alerts, and launch at login.
- Curl installer with verified downloads and update rollback, plus generated Homebrew casks.
- Separate Apple silicon and Intel app archives with SHA-256 checksums.

### Fixed

- Repeated Claude refreshes preserve probe metadata and wait for a recognized startup prompt.
- Recoverable provider failures preserve labeled last-known readings.

### Changed

- Concise public setup, contribution, privacy, and security instructions.
- Provider logos and consistent menu bar and app icons.
- Retired new status-line and embedded browser connections; existing restoration remains available.

### Limitations

- Claude Code integration remains experimental and has not passed live-account validation.
- Download builds are ad-hoc signed and not notarized by Apple.
- No API spending view, usage history, multi-account switching, or automatic app updater.
