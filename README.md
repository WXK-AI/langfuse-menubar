<p align="center">
  <img src="Design/IconSource/LangfuseMenubar-AppIcon-1024.png" width="128" alt="Langfuse Menubar app icon">
</p>

<h1 align="center">Langfuse Menubar</h1>

<p align="center">
  Your Langfuse usage, cost, latency, and health—one click away on macOS.
</p>

<p align="center">
  <a href="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml"><img src="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/release.yml"><img src="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/release.yml/badge.svg" alt="Release status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple" alt="macOS 14 or newer">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-6f42c1" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/WXK-AI/langfuse-menubar/releases/download/continuous/LangfuseMenubar-latest-macos.zip"><strong>Download the latest macOS build</strong></a>
  ·
  <a href="https://github.com/WXK-AI/langfuse-menubar/releases">All releases</a>
  ·
  <a href="#build-from-source">Build from source</a>
</p>

---

Langfuse Menubar is a polished, read-only monitoring client for Langfuse Cloud
and self-hosted Langfuse. It keeps today's spend, tokens, observations,
latency, errors, recent activity, and the models driving cost directly in the
macOS menu bar—without keeping a browser tab open.

## Highlights

- **Native menu-bar experience** — SwiftUI `MenuBarExtra`, light/dark mode, no
  Dock icon unless Settings is open.
- **CodexBar-inspired panel** — a compact, flat layout designed for fast
  scanning rather than a miniature web dashboard.
- **At-a-glance usage** — today's cost, tokens, observations, average latency,
  P95 latency, error count, and error rate, with an honest zero-usage state.
- **Cost context** — seven-day chart, change versus yesterday, daily limit
  progress, and up to five models ranked by cost.
- **Per-model usage** — input tokens, output tokens, total tokens when needed,
  and observation counts beside each cost-driving model.
- **Operational states** — loading, empty, stale, offline, rate-limited, and
  compatibility-degraded states keep the last successful snapshot visible.
- **Warnings** — optional daily-cost, P95-latency, and error-rate thresholds
  with edge-triggered native notifications.
- **Cloud and self-hosted** — configurable host URL with safe path
  normalization and support for Langfuse Cloud regions.
- **Privacy by design** — secret keys stay in macOS Keychain; requests are
  read-only and never fetch prompt or completion content.
- **Launch at login** — native `SMAppService` integration for properly signed
  builds.

## Install

### Download the latest build

1. Download
   **[LangfuseMenubar-latest-macos.zip](https://github.com/WXK-AI/langfuse-menubar/releases/download/continuous/LangfuseMenubar-latest-macos.zip)**.
2. Unzip it and move `LangfuseMenubar.app` to `/Applications`.
3. Open the app. Its icon or selected metric appears in the macOS menu bar.
4. Add your Langfuse connection in Settings and choose **Test Connection**.

The `continuous` download is rebuilt automatically from the latest verified
`main` branch. Until Apple Developer ID credentials are configured in this
repository, that build is ad-hoc signed: macOS may require
**Control-click → Open** the first time, and Launch at Login may be less
reliable. Versioned, Developer ID–signed releases open normally when the
signing and notarization secrets are available.

**System requirement:** macOS 14 Sonoma or newer.

### First launch

If macOS blocks an ad-hoc build, Control-click `LangfuseMenubar.app`, choose
**Open**, then confirm once. The app runs as a menu-bar utility and intentionally
stays out of the Dock unless its Settings window is open.

## Connect to Langfuse

In Langfuse, open **Project Settings → API Keys**, then copy or create a public
key and secret key. Langfuse Menubar asks for:

| Setting | Example |
|---|---|
| Display name | `Production` |
| EU Cloud | `https://cloud.langfuse.com` |
| US Cloud | `https://us.cloud.langfuse.com` |
| Self-hosted | `https://langfuse.example.com` or `http://127.0.0.1:3000` |
| Public key | Your project public key |
| Secret key | Your project secret key |

Authentication uses HTTP Basic Auth: the public key is the username and the
secret key is the password. The app safely appends the required Public API
paths to the configured base URL.

## Dashboard

| Surface | Information |
|---|---|
| Menu-bar label | Cost, token count, observation count, or icon only |
| Today | Today's USD cost, yesterday comparison, and daily-limit progress |
| Seven-day chart | Daily cost trend with an optional limit marker |
| Usage and health | Tokens, observations, average/P95 latency, errors, and error rate |
| Top models | Up to five models ranked by cost, with input/output tokens and observation counts |
| Freshness | Latest Langfuse activity and last successful refresh |

When no Langfuse activity has been recorded for the local day, the app displays
`$0.00` with **No usage yet today** instead of implying that metric data is
missing.

### Data sources

- Metrics use `GET {host}/api/public/v2/metrics` against the `observations`
  view.
- Model rows request cost, input tokens, output tokens, total tokens, and
  observation count in one grouped query. Older self-hosted servers
  automatically fall back to the compatible cost-only model query.
- Latest activity uses
  `GET {host}/api/public/v2/observations?fields=core&limit=1...`.
- The app requests observation core fields only. It never requests inputs,
  outputs, prompts, completions, or metadata field packs.
- “Today” follows the Mac's local calendar day and is converted to UTC
  timestamps for the API.

### Refresh behavior

- Totals refresh immediately at launch and on the selected 1, 5, 15, or
  30-minute interval, and each metric section (totals, top models, error
  levels, seven-day history) is scheduled independently on its own cadence.
- A section that fails is retried on a bounded backoff; healthy sections keep
  their own schedule and are never refetched early because a sibling failed.
- Manual refresh refetches totals and any section not under an active
  rate-limit pause or backoff.
- Overlapping refreshes are prevented, obsolete work is cancelled, and
  independently successful metric sections are retained.
- Metrics and observations have separate rate-limit pause buckets; a section's
  `Retry-After` pause is honored before any further request to that section.
- The request budget (Settings → Display) estimates this Mac's steady-state
  Metrics requests/day so it can stay within a shared organization allowance.
- Snapshots are scoped to the connection, credentials, time zone, and local
  reporting day. Changing any of them resets the display rather than letting
  one project/day's values appear under another.

### Error rate and health

- The error rate is computed from a paired health sample: errors and total
  observations come from the same count-by-level query, so a totals-only
  refresh can never move the displayed rate or clear a confirmed breach.

### Privacy

- Latest activity uses `GET {host}/api/public/v2/observations?fields=core&limit=1...`.
- The app requests observation core fields only. It never requests inputs,
  outputs, prompts, completions, or metadata field packs. On servers without
  the core-only endpoint, activity is shown as unavailable — the app does not
  fall back to the content-bearing legacy observations endpoint.

The default 30-minute totals interval uses approximately 66 Metrics API v2
requests per day (48 totals + 18 breakdown), plus roughly hourly
latest-activity requests against the general Observations API bucket.

## Privacy and security

- The secret key is stored only in macOS Keychain.
- Public key, host, and display preferences are stored in app preferences.
- Authorization headers, credentials, prompts, completions, trace inputs, and
  trace outputs are never logged.
- Network operations are read-only. The app does not modify or delete
  Langfuse data.
- A failed refresh does not erase the last successful snapshot.
- Threshold notifications are local macOS notifications; no push service is
  used.

For vulnerability reports, see [SECURITY.md](SECURITY.md).

## Build from source

### Requirements

- macOS 14 or newer
- Xcode with an Xcode 16 SDK
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
brew install xcodegen
git clone https://github.com/WXK-AI/langfuse-menubar.git
cd langfuse-menubar
xcodegen generate
open LangfuseMenubar.xcodeproj
```

Run the `LangfuseMenubar` scheme with **⌘R**, or use the command line:

```bash
xcodebuild \
  -scheme LangfuseMenubar \
  -destination 'platform=macOS' \
  test

xcodebuild \
  -scheme LangfuseMenubar \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  build
```

## Architecture

```text
LangfuseMenubar/
├── Models/       Domain values and decoded API data
├── Services/     API, Keychain, settings, formatting, and system integrations
├── State/        AppModel refresh lifecycle and presentation state
├── Views/        Menu-bar dashboard, onboarding, and settings
└── Resources/    Entitlements, asset catalogs, and app metadata
```

The codebase uses protocols and dependency injection for the API client,
Keychain, clock, notification center, and launch-at-login integration. The test
suite covers URL normalization, authentication, date ranges, metric queries,
response decoding, error mapping, refresh lifecycle, rate limits, thresholds,
formatting, and release-sensitive behavior.

## Releases

| Channel | Trigger | Distribution |
|---|---|---|
| Latest development build | Every push to `main` | Public `continuous` prerelease with a stable download URL |
| Versioned release | Push a `vX.Y.Z` tag | Public GitHub Release |
| Manual package | Actions → Release → Run workflow | Workflow artifact, optionally a GitHub Release |

Every release run regenerates the Xcode project, executes the full tests, builds
a universal `arm64` + `x86_64` app, verifies its signature, produces a ZIP and
SHA-256 checksum, and uploads both. When Apple release secrets are configured,
the same workflow signs with Developer ID, notarizes with Apple, staples the
ticket, and publishes that verified build instead.

See [docs/RELEASING.md](docs/RELEASING.md) for repository setup, signing
secrets, local packaging, and the release checklist.

Release history and user-facing changes are tracked in
[CHANGELOG.md](CHANGELOG.md).

## Contributing

Issues and focused pull requests are welcome. Please read
[CONTRIBUTING.md](CONTRIBUTING.md) before submitting a change, and never attach
real Langfuse credentials or trace content to an issue or test fixture.

## Troubleshooting

### The app does not appear in the menu bar

Quit any older copy, open `/Applications/LangfuseMenubar.app`, and check whether
macOS has hidden menu-bar items because of limited space. The app intentionally
does not stay in the Dock.

### Settings does not open

Open the popover and choose the gear button or press **⌘,**. The app temporarily
appears in the Dock while the Settings window is open.

### Endpoint not found

Enter the Langfuse base URL only, for example `http://127.0.0.1:3000`. Do not
append `/api/public`. The app constructs the API path.

### Keychain keeps asking for permission

Use a consistently signed build and choose **Always Allow** when macOS asks for
access to the app's Keychain item. Rebuilding with changing ad-hoc signatures
can cause macOS to ask again.

## Disclaimer

Langfuse Menubar is an independent community project and is not affiliated with
or endorsed by Langfuse.

The compact menu-bar experience is inspired by
[CodexBar](https://github.com/steipete/CodexBar).

## License

Langfuse Menubar is available under the [MIT License](LICENSE).
