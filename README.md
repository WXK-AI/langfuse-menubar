<p align="center">
  <img src="Design/IconSource/LangfuseMenubar-AppIcon-transparent.png" width="112" alt="Langfuse Menubar app icon">
</p>

<h1 align="center">Langfuse Menubar</h1>

<p align="center">
  A native macOS menu-bar dashboard for Langfuse usage, cost, latency, and health.
</p>

<p align="center">
  <a href="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml"><img src="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/release.yml"><img src="https://github.com/WXK-AI/langfuse-menubar/actions/workflows/release.yml/badge.svg" alt="Release status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple" alt="macOS 14 or newer">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
</p>

<p align="center">
  <a href="https://github.com/WXK-AI/langfuse-menubar/releases/download/continuous/LangfuseMenubar-latest-macos.zip"><strong>Download the latest macOS build</strong></a>
  ·
  <a href="https://github.com/WXK-AI/langfuse-menubar/releases">All releases</a>
  ·
  <a href="#build-from-source">Build from source</a>
</p>

---

Langfuse Menubar keeps the numbers developers check most often one click away:
today's spend, tokens, observations, latency, errors, recent activity, and the
models driving cost. It is a read-only monitoring client for Langfuse Cloud and
self-hosted Langfuse.

## Highlights

- **Native menu-bar experience** — SwiftUI `MenuBarExtra`, light/dark mode, no
  Dock icon unless Settings is open.
- **At-a-glance usage** — today's cost, tokens, observations, average latency,
  P95 latency, error count, and error rate.
- **Cost context** — seven-day chart, change versus yesterday, daily limit
  progress, and the top three models by cost.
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

### Download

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
| Cost hero | Today's USD cost, yesterday comparison, and daily-limit progress |
| Seven-day chart | Daily cost trend with an optional limit marker |
| Health grid | Tokens, observations, average/P95 latency, errors, and error rate |
| Top models | Three models with the highest cost |
| Freshness | Latest Langfuse activity and last successful refresh |

### Data sources

- Metrics use `GET {host}/api/public/v2/metrics` against the `observations`
  view.
- Latest activity uses
  `GET {host}/api/public/v2/observations?fields=core&limit=1...`.
- The app requests observation core fields only. It never requests inputs,
  outputs, prompts, completions, or metadata field packs.
- “Today” follows the Mac's local calendar day and is converted to UTC
  timestamps for the API.

### Refresh behavior

- Totals refresh immediately at launch and on the selected 1, 5, 15, or
  30-minute interval.
- Model, level, and seven-day breakdowns refresh at most every four hours,
  after a manual refresh, and around local midnight.
- Overlapping refreshes are prevented, obsolete work is cancelled, and
  independently successful metric sections are retained.
- Metrics and observations have separate rate-limit pause buckets.

The default 30-minute interval uses approximately 66 Metrics API v2 requests
per day, plus approximately 48 lightweight latest-activity requests against
the general Observations API bucket.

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
