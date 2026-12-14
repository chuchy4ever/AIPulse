# Contributing to AIPulse

## Building

### Prerequisites
- macOS 14 or later
- Xcode command line tools: `xcode-select --install`

### Build and Install

```bash
git clone https://github.com/chuchy4ever/AIPulse.git
cd AIPulse
./install.sh
```

This builds the app and installs it to `/Applications/AIPulse.app`.

### Build Only (Without Installation)

```bash
swift build -c release
```

Output: `./.build/release/AIPulse` (executable)

## Code Style

- **Language:** English for identifiers, class/function/variable names, comments
- **File organization:** `.swift` files in `Sources/AIPulse/`
- **Comments:** Explain *why*, not *what*. Assume the reader understands Swift
- **Text and UI strings:** Use `L.t("key", language)` from `Localization.swift`. Never hardcode user-facing text
- **Numbers and formatting:** Keep locale-aware formatters in `AppState` methods (`formatTokens`, `formatYAxisLabel`, etc.); call them from views

## Localization

All user-visible strings go through `L.t()`:

```swift
L.t("settings.title", config.language)
L.t("error.data_load_failed", language)
```

Strings are defined in `Localization.swift` as `[String: String]` dictionaries for each language (`cs` and `en`). Add both languages when adding a new key.

## Screenshots

`docs/popover.png` is produced by the app itself, not captured from the screen:

```bash
/Applications/AIPulse.app/Contents/MacOS/AIPulse --snapshot docs
```

It renders the popover offscreen at 2x with `ImageRenderer` and exits. Regenerate
it whenever the popover changes rather than taking a new screenshot by hand.

Only the popover is rendered, and only the popover can be: `ImageRenderer`
refuses anything AppKit-backed - `NavigationSplitView`, a segmented `Picker`,
`ProgressView`, `ScrollView` content - and draws a yellow placeholder block
instead, so the settings panes need a real screen capture. Snapshot mode also
skips the service watcher, so taking a picture never writes state or raises an
alert.

## Runtime Data

These files are generated at runtime and must never be committed:

```
~/.local/share/aipulse/
  report-v1.json     — last collected UsageReport
  scan-state-v1.json — how far each log file has been read
  pricing.json       — cached LiteLLM price list (refreshed daily)
  config.json        — user settings
  .token-*, .signed-in-at — sign-in markers (alert shown, reminder, rejected token)
```

These live outside the repository, so `.gitignore` never sees them. What it does
cover is a stray `config.json` left inside a working copy.

## Testing

```bash
swift test
```

Tests cover `AIPulseCore`: log scanning, prices, the calendar, aggregation,
limits, token refresh and sign-in, against fixtures and a stubbed HTTP layer -
no test touches your Keychain or the network. One test reads your real quota
and is skipped unless you ask for it:

```bash
AIPULSE_LIVE=1 swift test --filter testLiveUsageReadOnly
```

It only reads; it never refreshes the token.

## Submitting Changes

1. Fork and create a feature branch
2. Keep logic in `Sources/AIPulseCore` with a test; `Sources/AIPulse` only renders
3. Test: `./install.sh` and verify app runs and data loads
4. Commit with clear messages (English, imperative mood: "Add chart type selector")
5. Push and open a pull request

## Architecture Notes

- **`AIPulseCore/Sources`:** reads the outside world and nothing else - log scanner, price list, Keychain, OAuth and usage endpoints, status pages, CLI sign-in probes
- **`AIPulseCore/Domain`:** pure functions - `Periods` is the only place that decides about days, ISO weeks and months; aggregation, prices, limit and token rules
- **`AIPulseCore/Contract`:** `UsageReport` v1, the single typed model the UI renders
- **`AIPulseCore/Services`:** `Collector` (actor) runs collection and limit refresh one at a time; `TokenKeeper` (actor) renews the token at most once at a time
- **`AIPulse`:** `AppState` holds the report and config and drives the timer; SwiftUI views only display, they do not sort or sum
- **Localization:** `L.t()` bridges `config.language` and string dictionaries

## Privacy and Security

- App reads local files only; no telemetry or remote logging
- OAuth token lives only in AIPulse's own Keychain record; never written to disk or logs
- Service status fetched from public status pages (status.claude.com, status.openai.com)
- User config and collected data stay on disk in `~/.local/share/aipulse/`

Respect this boundary: don't add remote logging, analytics, or crash reporting without explicit user consent.
