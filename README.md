# Langfuse Menubar

Native macOS menu-bar app for at-a-glance Langfuse usage (today’s cost, tokens, observations, latency, errors, top models). Read-only monitoring client.

**Requirements:** macOS 14+, Xcode 15+, [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Build & run

```bash
# Install XcodeGen once
brew install xcodegen

# Generate the Xcode project
cd /path/to/langfuse-menubar
xcodegen generate

# Open in Xcode
open LangfuseMenubar.xcodeproj

# Or build from the CLI
xcodebuild -scheme LangfuseMenubar -configuration Debug build
xcodebuild -scheme LangfuseMenubar -destination 'platform=macOS' test
```

Run the app from Xcode (⌘R). It appears in the menu bar (no Dock icon by default — `LSUIElement`).

## What’s shown

**Menu bar** (configurable): today’s cost, today’s tokens, observation count, or icon only.

**Popover dashboard** (local calendar day):

| Metric | Source |
|--------|--------|
| Today’s cost | `sum_totalCost` |
| Tokens | `sum_totalTokens` |
| Observations | `count_count` |
| Avg / P95 latency | `avg_latency` / `p95_latency` (ms) |
| Errors | `count_count` grouped by `level` (best-effort; omitted if unsupported) |
| Top models | top 3 by `sum_totalCost` on `providedModelName` |
| Last refresh | local timestamp |

All metrics use Metrics API v2 query variations against the same endpoint.

## Langfuse credentials

1. Open your Langfuse project → **Settings → API Keys**.
2. Create or copy a **public key** and **secret key**.
3. Host URL examples:
   - EU Cloud: `https://cloud.langfuse.com`
   - US Cloud: `https://us.cloud.langfuse.com`
   - Self-hosted: your base URL, e.g. `https://langfuse.example.com` (no trailing path required)

On first launch, enter display name, host, public key, and secret key, then **Test Connection**.

## Authentication

Requests use **HTTP Basic Auth**:

- Username = public key  
- Password = secret key  

Metric data comes from Metrics API v2:

`GET {host}/api/public/v2/metrics?query=<json>`

## Privacy & security

- **Secret key** is stored only in the macOS **Keychain** (never `UserDefaults`, logs, or source).
- Public key and host live in app preferences; secret is Keychain-backed.
- The app never logs authorization headers, keys, prompts, completions, or trace I/O.
- Network access is read-only (metrics queries only).

## Self-hosted

Point the host URL at your instance base URL. The app appends `/api/public/v2/metrics`. Ensure public API keys are enabled and Metrics API v2 is available on your Langfuse version.

## Architecture

| Layer | Role |
|--------|------|
| Models | Connection config, `DailyMetrics` / `UsageSnapshot`, menu bar metric, errors |
| Services | Keychain, URL normalize, date range, query builders, response decode, `DailyMetricsAssembler`, API client, formatters, settings |
| State | `AppModel` — refresh lifecycle, stale snapshot, test connection, display helpers |
| Views | Menu bar label, popover dashboard, settings, onboarding |

Refresh fires three Metrics API queries (totals required; top models and count-by-level best-effort with shorter timeouts). Optional-query failures leave Top models empty and/or Errors as `—` without failing the whole refresh. If the multi-metric totals query returns HTTP 400 (older self-hosted), the client falls back once to a cost-only query.

## License

Use and modify freely for your own projects. Not affiliated with Langfuse.
