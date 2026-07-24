# Langfuse Menubar

Native macOS menu-bar app for at-a-glance Langfuse usage (today’s cost, tokens, observations, latency, errors, top models). Read-only monitoring client.

[![CI](https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml/badge.svg)](https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml)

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

# Release configuration (local unsigned / ad-hoc as configured by your signing settings)
xcodebuild -scheme LangfuseMenubar -configuration Release build
```

Run the app from Xcode (⌘R). It appears in the menu bar (no Dock icon by default — `LSUIElement`). A Dock icon appears only while **Settings** is open (activation policy switches to `.regular`), then hides again when Settings closes (`.accessory`).

## Download a private test build

The GitHub **Release** workflow can create a downloadable ad-hoc-signed test
build without Apple credentials:

1. Open **Actions → Release → Run workflow**.
2. Enter a numeric version such as `0.1.0`.
3. Leave **Create a GitHub Release** off for an artifact-only test run.
4. Download `LangfuseMenubar-<version>-adhoc` from the completed run.
5. Unzip the artifact and open `LangfuseMenubar.app` on macOS 14 or newer.

Because this artifact is ad-hoc signed rather than notarized, macOS may require
**Control-click → Open** the first time. Launch at login is only reliable in the
Developer ID–signed build.

For local packaging, run:

```bash
VERSION=0.1.0 BUILD_NUMBER=1 scripts/package-release.sh
```

The ZIP and SHA-256 checksum are written under `build/release`. See
[docs/RELEASING.md](docs/RELEASING.md) for CI, Developer ID signing,
notarization, tagging, and GitHub Release instructions.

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
| Last activity | latest observation `startTime` via Observations API v2 (`fields=core&limit=1`, 7-day window) |
| Last refresh | local timestamp (totals) |

Optional **warning thresholds** (Settings → Warnings): daily cost (USD), P95 latency (ms), error rate (%). Empty field = off. Thresholds are stored in UserDefaults (`errorRateWarning` as a fraction `0…1`). Breaches show a non-color-only badge (SF Symbol triangle + “Above threshold” / per-metric label) in the popover and a subtle triangle on the menu bar. Accessibility labels include warning state, plus offline / rate-limited / stale when applicable.

### Threshold notifications

When a warning threshold is **first crossed** (edge-triggered), the app can post a **local** macOS notification via `UNUserNotificationCenter` (alert + sound). No push server, no APS entitlement, and notification bodies never include API keys or secrets.

- **Settings → Warnings → “Send notifications for warnings”** — default **on**. Turn off to keep in-app badges only.
- **Authorization** — requested lazily on the first breach (or when the toggle is turned on). If the user denies permission, posts are skipped silently; popover / menu-bar warning badges still work.
- **Dedupe** — within a session, each alert kind fires at most once per breach episode (no spam while still over threshold). Recovery clears the delivered/pending notification for that kind. Session-scoped: a still-breached metric may notify once again after relaunch.
- Identifiers: `langfuse.threshold.cost` / `.p95Latency` / `.errorRate`.

**Currency display** (Settings → Display): symbol (`$1.42`) or code (`USD 1.42`). Amounts are always USD from the API — presentation only, no conversion.

Daily totals/breakdown use Metrics API v2 query variations against the metrics endpoint. **Last activity** uses Observations API v2 **core fields only** (`GET {host}/api/public/v2/observations?fields=core&limit=1&fromStartTime=…&toStartTime=…`, 7-day window) — never `io`, `metadata`, `prompt`, or other non-core field packs. Activity is best-effort on the same cadence as totals; failure does not wipe metrics.

## Launch at login

Settings → **General → Launch at login** uses `SMAppService.mainApp` (no separate login-item helper target).

1. Turn the toggle **on**. The app calls `SMAppService.mainApp.register()`.
2. On first enable, macOS may require approval under **System Settings → General → Login Items**. The Settings UI shows a caption when status is `requiresApproval`.
3. User intent is stored in preferences (`launchAtLoginDesired`) and re-applied on next launch if the system registration drifted.
4. Turn the toggle **off** to `unregister()` and clear the desired flag.
5. If register/unregister fails (signing/sandbox), an error caption is shown; the toggle reverts to the live system status.

Requires a **properly signed** main app bundle for `SMAppService.mainApp` to work reliably. Debug/local ad-hoc runs often fail `register()` depending on codesign identity — see [Signing note](#signing-note).

## Refresh cadence & rate-limit budgeting

Metrics API v2 allows **one dimensions set per query**, so the app never invents a dual-dimension “models + levels” query. Instead it budgets two refresh units:

| Unit | Queries | Cadence |
|------|---------|---------|
| **Totals** (cost, tokens, count, latency) | 1 required request (cost-only fallback on HTTP 400 → degraded / cost-only caption) | Every selected refresh interval (**default 30 minutes**) |
| **Latest activity** | 1 best-effort Observations v2 request (`fields=core&limit=1` + 7-day `fromStartTime`/`toStartTime` window) | Same cadence as totals (companion; soft-fail keeps prior activity; counts against the **general** API bucket, not Metrics-v2) |
| **Breakdown pack** (top models + error counts + 7-day cost sparkline) | 3 best-effort requests (`providedModelName`, `level`, `timeDimension: day`), fired together when due | At most **once per 4 hours**, plus manual Refresh, plus first successful connection after launch / credentials save, plus local-midnight roll |

At the default **30-minute** totals interval that is about **48 totals + 18 breakdown** Metrics-v2 requests/day (6 breakdown cycles × 3 queries) ≈ **66 Metrics-v2 requests/day**, plus ~**48 activity** requests/day against the separate general Observations API bucket — still within Langfuse Cloud Hobby’s **100 metrics requests/day** quota. Prefer the 30 min default (or self-hosting) for 1–15 min intervals.

- **Test Connection** issues a **single totals request** only (no models/levels/activity).
- On **HTTP 429**, metrics and observations are tracked as **separate pause buckets**. Metrics 429 pauses automatic timer / wake / midnight metrics refreshes (default 15 minutes if `Retry-After` is missing) and shows “Rate limited — retrying later”. Observations 429 pauses **activity only** (caption “Activity paused (rate limited)”) and does **not** mark fresh totals stale or flip Connected → rate-limited. Manual Refresh may still run; a further 429 extends the relevant pause.
- **Offline** (`URLError` not-connected / connection-lost / cannot-find-host / DNS / data-not-allowed): status shows **Offline** (`wifi.slash`). Last successful snapshot is kept and marked **stale** when prior data exists. Automatic refresh resumes when connectivity returns on the next timer/wake/manual path.
- **System wake** (`NSWorkspace.didWakeNotification`): if credentials are present and metrics auto-refresh is not rate-limited, triggers a refresh (`forceBreakdown: false`; planner still pulls breakdown when 4h-stale).
- **Local midnight**: shortly after local midnight (+ ~1s), forces a refresh with breakdown so the “today” window rolls. Reschedules for the next midnight. Skipped while metrics-rate-limited or without credentials.
- Totals and breakdown keep **independent timestamps** (models vs levels stamped per successful secondary); a failed secondary query does not wipe previously good top-models / error data. Activity failures never mark totals stale; empty successful activity shows “No recent activity”.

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

`GET {host}/api/public/v2/observations?fields=core&limit=1&fromStartTime=…&toStartTime=…`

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
| Models | Connection config, `DailyMetrics` / `UsageSnapshot`, menu bar metric, currency display style, errors (incl. offline) |
| Services | Keychain, URL normalize, date range (`nextLocalMidnight`), query builders, response decode, `DailyMetricsAssembler`, `RefreshPlanner`, `ThresholdEvaluator`, `ThresholdAlertEvaluator` + `ThresholdNotifier` (local notifications), API client, formatters, settings, `LaunchAtLoginController` (`SMAppService`), `ActivationPolicyController` (Dock while Settings open) |
| State | `AppModel` — refresh lifecycle, rate-limit pause, offline/stale snapshot, wake + midnight refresh, threshold warnings + edge-triggered notifications, launch-at-login reconcile, test connection, display helpers |
| Views | Menu bar label, popover dashboard, settings, onboarding |

Totals refresh uses one Metrics API query (required; cost-only fallback on HTTP 400 marks the snapshot as compatibility-degraded). Latest activity is a best-effort Observations API v2 call (`fields=core&limit=1` + 7-day start-time window) on the same cadence; it never requests or decodes input/output. Breakdown is a separate scheduled unit (4h) with three best-effort queries (models, levels, and the 7-day `timeDimension: day` cost series) with shorter timeouts; secondary 429s pause metrics. Optional non-429 secondary failures leave Top models, Errors, and the sparkline unchanged from the last good breakdown rather than failing the whole refresh.

## Signing note

| Configuration | Typical codesign | Notes |
|---------------|------------------|--------|
| **Debug** | Local / ad-hoc / personal team | Fine for development. `SMAppService.mainApp.register()` may fail or require repeated Login Items approval. |
| **Release** | Developer ID Application (distribution) or Apple Development / Mac App Distribution as appropriate | Needed for reliable Launch at Login and for notarized distribution outside the Mac App Store. |

- Menu-bar agent apps still need a signed main bundle for `SMAppService`.
- Notarization / staple / hardened runtime are **out of band** for day-to-day Debug iteration; perform them on a Mac with your signing identity before shipping.
- Do not commit certificates, provisioning profiles, or notarization credentials.

## Release checklist

Manual QA before shipping a build (Cloud + self-hosted where you have access):

1. **Test Connection** — Cloud (EU and/or US) and at least one self-hosted base URL; expect success / clear auth errors.
2. **Metrics populate** — After save, popover shows today’s cost, tokens, observations, latency; top models / errors when breakdown succeeds; last activity when Observations v2 is available.
3. **Thresholds** — Set low cost / P95 / error-rate warnings; confirm popover “Above threshold”, menu bar triangle, and accessibility wording. With notifications enabled, confirm a single local notification on first breach and that recovery clears it; deny permission once and confirm badges still work without a crash.
4. **Launch at login** — Toggle on; approve under **System Settings → General → Login Items** if prompted; relaunch session or reboot smoke; toggle off cleans registration.
5. **Settings Dock icon** — Opening Settings shows Dock icon; closing Settings returns to menu-bar-only (no lingering Dock icon).
6. **Offline** — Enable airplane mode (or unplug network); refresh shows **Offline** (`wifi.slash`), keeps last data as stale; restore network and refresh recovers to Connected.
7. **Rate limit** — If you can induce HTTP 429 (or mock), confirm automatic refresh pauses, caption “Rate limited — retrying later”, manual Refresh still allowed.
8. **Midnight / wake smoke** — Optional overnight: after local midnight, “today” window rolls (cost/tokens reset or match new day). After sleep/wake, a refresh runs when not rate-limited (check last refresh time).
9. **Quit cleanup** — Quit from popover; no orphaned refresh after terminate.
10. **Release build** — `xcodebuild -scheme LangfuseMenubar -configuration Release build` on a Mac; sign/notarize separately with your identity.

The automated CI and release workflows cover project generation, unit tests,
universal Release builds, downloadable test artifacts, optional Developer ID
signing and notarization, checksums, and tag-based GitHub Releases. Manual UI,
notification-permission, and live-service checks remain required.

## License

Use and modify freely for your own projects. Not affiliated with Langfuse.
