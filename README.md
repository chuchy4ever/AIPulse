# AIPulse

Monitor AI agent usage and limits in your macOS menu bar.

## Overview

AIPulse is a lightweight menu bar application that tracks your spending and quota consumption for coding AI agents—Claude Code and OpenAI Codex. It displays session and weekly usage limits in real time, ensuring you never exceed your budget without knowing it.

AIPulse reads your local agent logs and your own account quota. It runs entirely on your machine and sends nothing to third parties.

<p align="center">
  <img src="docs/popover.png" alt="The AIPulse popover: weekly gauge, session and weekly limits, per-day usage and a model breakdown" width="376">
</p>

## Features

- **Real-time usage tracking** — displays current consumption from Claude Code and Codex
- **Quota alerts** — session and weekly limits with countdown to reset
- **Usage patterns** — graphs by day of week, model breakdown (weekly and total), history by day/week/month
- **Service status** — live incident and component status from Anthropic and OpenAI
- **Outage alerts** — per-component, opt-in: pick the services you want to hear about
- **Flexible display** — five bar styles: text, compact dot, progress bar, battery, or icon + bar
- **Both providers** — sign in to Claude Code and Codex separately, from the app
- **Multi-language** — Czech and English, settable in preferences
- **Configurable collection** — choose refresh interval (default 5 minutes) and work week length
- **Fast limits refresh** — quota percentages refresh in under a second, without a full collection
- **One app, one language** — everything is Swift inside the app; no scripts, no Python, nothing runs when it is quit

## Requirements

- macOS 14 or later
- Xcode command line tools (Swift 5.9+)
- Claude Code installed and logged in

## Installation

```bash
git clone https://github.com/chuchy4ever/AIPulse.git
cd AIPulse
./install.sh
```

The script will:

1. Create `~/.local/share/aipulse/` for data
2. Migrate data from any old installation
3. Build the app in release mode
4. Create the app bundle at `/Applications/AIPulse.app`
5. Code-sign the app with your Apple Development identity (ad-hoc when there is none)
6. Remove the launchd job, scripts and data files left by older versions
7. Launch the app

## How It Works

```
~/.claude/projects/**/*.jsonl        api.anthropic.com/api/oauth/usage
            ↓                                    ↓
   ClaudeLogScanner                     LimitsService + TokenKeeper
   (incremental, line by line)          (Keychain, token refresh)
            ↓                                    ↓
            └──────────── Collector (actor) ─────┘
                               ↓        ← status pages, CLI sign-in state, LiteLLM prices
                     UsageReport (typed contract)
                               ↓
                 ~/.local/share/aipulse/report-v1.json
                               ↓
                        menu bar + popover
```

The code is a Swift package with two targets. `AIPulseCore` holds everything
that is not UI, in layers: `Sources/` reads the outside world (logs, Keychain,
HTTP), `Domain/` is pure functions (calendar, aggregation, prices, limit and
token rules), `Contract/` is the typed `UsageReport` the UI renders, and
`Services/` wires them together. `AIPulse` is only the app and its views.

**Collection cycle:**

- The app collects at launch and then every N minutes (default 5, configurable in the app)
- Logs are read line by line, and only the part added since the last run, so memory stays in tens of megabytes no matter how large the history grows
- Costs come from the LiteLLM price list, refreshed once a day, and are computed at aggregation time — a new model gets its price as soon as the list knows it
- Limits refresh on demand without a full collection; the same actor runs both, so they never overwrite each other

**Privacy and security**

- The app reads only local files: `~/.claude/projects/` (agent logs) and its own data directory `~/.local/share/aipulse/`.
- The only outbound requests are to `api.anthropic.com` (your quota), `status.claude.com` / `status.openai.com` (service status) and, once a day, the LiteLLM price list on `raw.githubusercontent.com`.
- The OAuth token is never written to disk, never logged, and never sent anywhere except Anthropic's own API.
- No telemetry, no analytics, no third-party services.

**Do not paste `report-v1.json` into a bug report.** It carries your sign-in
state and your full spend history. When you report a problem, quote the error
message instead, and strip the `auth` block from anything you attach.

**One thing you should know before installing.** To read your quota, AIPulse signs in to your Claude account with OAuth and keeps its own token in your macOS Keychain (record `AIPulse-credentials`, separate from Claude Code's). Anthropic's terms cover using a Claude subscription through Anthropic's own products, and a third-party tool reading that token is not clearly within them. The token stays on your machine and is used only to query your own usage, but this is your call to make, not ours. If you are not comfortable with it, the token history features still work without it — only the session and weekly percentages will be unavailable.

## Signing in

Settings → Sign-in has a tile for each provider, and the panel below follows
whichever one is selected - Claude Code shows the account e-mail and plan, Codex
shows how it is authenticated and against which account.

Claude signs in in the browser: the app opens the authorization page and waits
for the redirect on a local port (OAuth with PKCE), so there is nothing to copy
or paste. The token is renewed automatically before it expires. When it cannot
be renewed, the app says so once and offers to sign in again; about 24 days after
a sign-in it reminds you that the sign-in will soon run out.

Codex runs `codex login`, which opens a browser and completes on its own local
callback; the app polls `codex login status` until it reports success.

## Outage alerts

Settings → Notifications has a tab per provider and lists that provider's
components - six for Claude, around twenty-five for Codex - each with a checkbox
and a dot showing its current state, plus select-all and clear for the whole tab.
A tab that has something enabled says so in its label. Nothing is selected by
default, so no alerts are sent until you pick something.

An alert goes out when a selected component leaves `operational`, and again when
it comes back. A component seen for the first time is only recorded, never
announced, so installing does not set off an avalanche. The check runs whenever
the app reloads its data, which is every 60 seconds; the data itself is at most
as fresh as the last collection.

Alerts are posted with AppleScript run inside the app rather than by shelling out
to `osascript`, so macOS credits them to this bundle and shows its icon.
`UNUserNotificationCenter` is not an option here: it is reserved for apps signed
with a real Developer ID and refuses an ad-hoc signature outright with
*"Notifications are not allowed for this application"*, even from
`/Applications`.

## Configuration

Configuration file: `~/.local/share/aipulse/config.json`

| Key | Type | Values | Default | Meaning |
|---|---|---|---|---|
| `activeProvider` | string | `"claude"`, `"codex"` | `"claude"` | Which provider to display in bar metrics |
| `barMetric` | string | `"weekly"`, `"session"`, `"tokens"` | `"weekly"` | What to show in menu bar: percent to limit or token count |
| `barStyle` | string | `"percentage"`, `"compact"`, `"progressBar"`, `"batteryClassic"`, `"iconWithBar"` | `"percentage"` | Menu bar appearance: text only, dot, bar, battery icon, or icon+text |
| `workDays` | int | 1–7 | 5 | Days per week to use for "daily budget" calculations |
| `refreshMinutes` | int | 5, 10, 15, 30, 60 | 5 | Interval for data collection (minutes) |
| `language` | string | `"cs"`, `"en"` | `"cs"` | UI language |
| `historyPeriod` | string | `"day"`, `"week"`, `"month"` | `"week"` | Default view in history tab |
| `notifyServices` | string[] | `"anthropic:<id>"`, `"openai:<id>"` | `[]` | Components to raise outage alerts for; set through Settings → Notifications |

Example:

```json
{
  "activeProvider": "claude",
  "barMetric": "weekly",
  "barStyle": "percentage",
  "language": "en",
  "refreshMinutes": 5,
  "workDays": 5,
  "historyPeriod": "week",
  "notifyServices": []
}
```

## Uninstalling

```bash
rm -rf /Applications/AIPulse.app
rm -rf ~/.local/share/aipulse
```

Or from the app: Settings → Sign-in → Log out (removes the OAuth session) → quit app → manually delete as above.

## Troubleshooting

**Everything reads zero, history is empty**
- Rename `~/.local/share/aipulse/scan-state-v1.json` rather than deleting it; the next collection reads all logs from the start. That file is also your history: Claude Code deletes old transcripts, so days older than its cleanup period exist nowhere else. A copy no older than a day sits next to it as `scan-state-v1.json.bak`
- The `errors` array in `~/.local/share/aipulse/report-v1.json` says which source failed

**No limits showing**
- Sign in again in Settings → Sign-in; the limits come from AIPulse's own sign-in, not from Claude Code's

**Data stopped updating**
- Collection runs only while AIPulse is running; keep it in Login Items (Settings → General)

**Very old data**
- Increase the collection frequency in Settings → General → Update every

## License

MIT — Jan Chuchvalec, 2026.
