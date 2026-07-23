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

Run the app from Xcode (⌘R). It appears in the menu bar (no Dock icon by default — `LSUIElement`). A Dock icon appears only while **Settings** is open (activation policy switches to `.regular`), then hides again when Settings closes (`.accessory`).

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
| Error rate | `errorCount / observationCount` when both known and observations > 0 |
| Top models | top 3 by `sum_totalCost` on `providedModelName` |
| Last activity | latest observation `startTime` via Observations API v2 (`fields=core&limit=1`) |
| Last refresh | local timestamp (totals) |

Optional **warning thresholds** (Settings → Warnings): daily cost (USD), P95 latency (ms), error rate (%). Empty field = off. Thresholds are stored in UserDefaults (`errorRateWarning` as a fraction `0…1`). Breaches show a non-color-only badge (SF Symbol triangle + “Above threshold” / per-metric label) in the popover and a subtle triangle on the menu bar. Accessibility labels include warning state.

**Currency display** (Settings → Display): symbol (`$1.42`) or code (`USD 1.42`). Amounts are always USD from the API — presentation only, no conversion.

Daily totals/breakdown use Metrics API v2 query variations against the metrics endpoint. **Last activity** uses Observations API v2 **core fields only** (`GET {host}/api/public/v2/observations?fields=core&limit=1`) — never `io`, `metadata`, `prompt`, or other non-core field packs. Activity is best-effort on the same cadence as totals; failure does not wipe metrics.

## Launch at login

Settings → **General → Launch at login** uses `SMAppService.mainApp` (no separate login-item helper target).

1. Turn the toggle **on**. The app calls `SMAppService.mainApp.register()`.
2. On first enable, macOS may require approval under **System Settings → General → Login Items**. The Settings UI shows a caption when status is `requiresApproval`.
3. User intent is stored in preferences (`launchAtLoginDesired`) and re-applied on next launch if the system registration drifted.
4. Turn the toggle **off** to `unregister()` and clear the desired flag.
5. If register/unregister fails (signing/sandbox), an error caption is shown; the toggle reverts to the live system status.

Requires a properly signed main app bundle for `SMAppService.mainApp` to work in practice (Debug local runs may fail register depending on codesign).

## Refresh cadence & rate-limit budgeting

Metrics API v2 allows **one dimensions set per query**, so the app never invents a dual-dimension “models + levels” query. Instead it budgets two refresh units:

| Unit | Queries | Cadence |
|------|---------|---------|
| **Totals** (cost, tokens, count, latency) | 1 required request (cost-only fallback on HTTP 400) | Every selected refresh interval (**default 30 minutes**) |
| **Latest activity** | 1 best-effort Observations v2 request (`fields=core&limit=1`) | Same cadence as totals (companion; soft-fail keeps prior activity) |
| **Breakdown pack** (top models + error counts) | 2 best-effort requests (`providedModelName`, `level`), fired together when due | At most **once per hour**, plus manual Refresh, plus first successful connection after launch / credentials save |

At the default 30-minute totals interval that is about **~72 totals + ~72 activity requests/day**, plus up to **~48 breakdown requests/day** (24× models + 24× levels), instead of ~864 if every tick fetched the full pack at 5 minutes.

- **Test Connection** issues a **single totals request** only (no models/levels/activity).
- On **HTTP 429** (metrics or activity), the client reads `Retry-After` (delta-seconds or HTTP-date) and pauses **automatic** timer refreshes until that time (default 15 minutes if the header is missing). Manual Refresh may still run; a further 429 extends the pause. Status shows “Rate limited — retrying later”.
- Totals and breakdown keep **independent timestamps**; a failed secondary query does not wipe previously good top-models / error data. Activity failures (except 429) leave the previous last-activity time unchanged.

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

Last activity comes from Observations API v2 (core fields only):

`GET {host}/api/public/v2/observations?fields=core&limit=1`

## Privacy & security

- **Secret key** is stored only in the macOS **Keychain** (never `UserDefaults`, logs, or source).
- Public key and host live in app preferences; secret is Keychain-backed.
- The app never logs authorization headers, keys, prompts, completions, or trace I/O.
- Observations requests use `fields=core` only and the UI stores **activity timestamp only** (not observation ids, inputs, or outputs).
- Network access is read-only (metrics queries + observations core list).

## Self-hosted

Point the host URL at your instance base URL. The app appends `/api/public/v2/metrics` and `/api/public/v2/observations`. Ensure public API keys are enabled and Metrics API v2 / Observations API v2 are available on your Langfuse version.

## Architecture

| Layer | Role |
|--------|------|
| Models | Connection config, `DailyMetrics` / `UsageSnapshot`, menu bar metric, currency display style, errors |
| Services | Keychain, URL normalize, date range, query builders, response decode, `DailyMetricsAssembler`, `RefreshPlanner`, `ThresholdEvaluator`, API client, formatters, settings, `LaunchAtLoginController` (`SMAppService`), `ActivationPolicyController` (Dock while Settings open) |
| State | `AppModel` — refresh lifecycle, rate-limit pause, stale snapshot, threshold warnings, launch-at-login reconcile, test connection, display helpers |
| Views | Menu bar label, popover dashboard, settings, onboarding |

Totals refresh uses one Metrics API query (required; cost-only fallback on HTTP 400). Latest activity is a best-effort Observations API v2 call (`fields=core&limit=1`) on the same cadence; it never requests or decodes input/output. Breakdown is a separate scheduled unit that still needs two one-dimension queries (models + levels) with shorter timeouts. Optional-query failures leave Top models and/or Errors unchanged from the last good breakdown rather than failing the whole refresh.

## License

Use and modify freely for your own projects. Not affiliated with Langfuse.
