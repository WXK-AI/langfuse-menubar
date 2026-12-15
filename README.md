<p align="center">
  <img src="Design/IconSource/LangfuseMenubar-AppIcon-1024.png" width="128" alt="Langfuse Menubar app icon">
</p>

<h1 align="center">Langfuse Menubar</h1>

<p align="center">
  Your Langfuse cost, usage, latency, and health, one click away in the macOS menu bar.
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

Langfuse Menubar is a native, read-only SwiftUI menu-bar client for Langfuse
Cloud and self-hosted Langfuse. It keeps today's spend, tokens, observations,
latency, errors, latest activity, and the models driving cost in the macOS menu
bar, so you don't need a browser tab open to keep an eye on them.

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [Connect to Langfuse](#connect-to-langfuse)
- [Settings](#settings)
- [What the panel shows](#what-the-panel-shows)
- [How data is fetched](#how-data-is-fetched)
- [Privacy and security](#privacy-and-security)
- [Build from source](#build-from-source)
- [Project structure](#project-structure)
- [Releases](#releases)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [Disclaimer](#disclaimer)
- [License](#license)

## Features

- **Native menu-bar app.** Built with SwiftUI `MenuBarExtra`, supports light
  and dark mode, and stays out of the Dock unless Settings is open.
- **Compact panel.** A flat, CodexBar-inspired layout designed for quick
  scanning rather than a miniature web dashboard.
- **Today at a glance.** Cost, tokens, observations, average and P95 latency,
  error count, and error rate. A day with no activity shows `$0.00` and
  "No usage yet today" rather than a missing value.
- **Cost context.** A seven-day cost chart, the change versus yesterday, and
  progress toward your daily cost limit.
- **Top models.** Up to five models ranked by cost, with input tokens, output
  tokens, total tokens where needed, and observation counts.
- **Resilient states.** Loading, empty, stale, offline, rate-limited, and
  limited-compatibility states keep the last successful data on screen.
- **Warnings.** Optional daily-cost, P95-latency, and error-rate thresholds
  with in-panel badges and edge-triggered local macOS notifications.
- **Cloud and self-hosted.** Works with Langfuse Cloud regions and self-hosted
  instances, including a fallback for older self-hosted servers.
- **Keychain storage.** The secret key is stored in the macOS Keychain, and all
  requests are read-only.
- **Launch at login** through the native `SMAppService` API.

## Requirements

- macOS 14 Sonoma or newer
- A Langfuse project public key and secret key

## Install

### Download a build

1. Download
   [LangfuseMenubar-latest-macos.zip](https://github.com/WXK-AI/langfuse-menubar/releases/download/continuous/LangfuseMenubar-latest-macos.zip),
   or pick a versioned build from the [releases page](https://github.com/WXK-AI/langfuse-menubar/releases).
2. Unzip it and move `LangfuseMenubar.app` to `/Applications`.
3. Open the app, then click its item in the menu bar (it shows `—` until a
   connection is set up). On first use, the Settings window opens.
4. Enter your Langfuse details, choose **Test Connection**, then
   **Save & Continue**.

The `continuous` download is rebuilt automatically from the latest `main`
commit that passes the tests. Unless Apple Developer ID signing secrets are
configured for the repository, builds are ad-hoc signed and published as
prereleases. In that case:

- macOS may block the first launch. Control-click `LangfuseMenubar.app`,
  choose **Open**, and confirm once.
- Launch at login may be less reliable than with a Developer ID-signed build.

Each release also includes a `.sha256` file you can use to verify the download.

## Connect to Langfuse

In Langfuse, open **Project Settings → API Keys** and create or copy a public
key and secret key. The app asks for:

| Field | Example |
|---|---|
| Display name | `Production` (defaults to `Langfuse`) |
| Host URL, EU Cloud | `https://cloud.langfuse.com` (default) |
| Host URL, US Cloud | `https://us.cloud.langfuse.com` |
| Host URL, self-hosted | `https://langfuse.example.com` or `http://127.0.0.1:3000` |
| Public key | Your project public key (`pk-lf-…`) |
| Secret key | Your project secret key |

Host URL rules:

- Enter the base URL only. The app appends the Public API paths itself, so
  don't add `/api/public`.
- If you leave out the scheme, `https://` is assumed.
- HTTPS is required. Plain HTTP is accepted only for `localhost`, `127.0.0.1`,
  and `::1`.
- User names, passwords, query strings, fragments, and `..` path segments are
  rejected.

The app authenticates with HTTP Basic Auth, using the public key as the user
name and the secret key as the password.

## Settings

Open Settings from the gear button in the panel or with **⌘,**.

| Section | Setting | Values | Applied |
|---|---|---|---|
| General | Launch at login | On or off | Immediately |
| Connection | Display name, Host URL, Public key, Secret key | See above | On **Save** |
| Display | Menu bar shows | Today's cost (default), Today's tokens, Observations, Icon only | Immediately |
| Display | Currency | Symbol (`$1.42`, default) or Code (`USD 1.42`) | Immediately |
| Display | Refresh interval | 1, 5, 15, or 30 minutes (default 30) | Immediately |
| Warnings | Send notifications for warnings | On (default) or off | Immediately |
| Warnings | Daily cost (USD), P95 latency (ms), Error rate (%) | A number, or empty to turn the warning off | On **Save** |

Notes:

- Langfuse reports cost in USD. The currency setting only changes the label;
  no conversion takes place.
- The daily cost warning also serves as the daily limit shown in the panel's
  progress bar and chart.
- When a warning is breached, the panel names the threshold that was crossed,
  and the menu-bar text (in any mode other than Icon only) ends with `!`. A
  notification is posted once when a breach starts and removed when it
  recovers. macOS asks for notification permission the first time.

## What the panel shows

| Area | Information |
|---|---|
| Header | Connection name and status |
| Today | Today's cost, change versus yesterday, and daily-limit progress |
| Last 7 days | Daily cost bars, with an optional limit marker |
| Metrics | Tokens, observations, average and P95 latency, errors, and error rate |
| Top models | Up to five models by cost, with input/output tokens and observation counts |
| Footer | Latest Langfuse activity, last successful refresh, and actions |

Panel shortcuts: **⌘R** refreshes, **⌘,** opens Settings, and **⌘Q** quits.
**Open Langfuse** opens your configured host in the default browser.

## How data is fetched

### Endpoints

- Metrics use `GET {host}/api/public/v2/metrics` against the `observations`
  view. "Today" is the Mac's local calendar day, sent to the API as UTC
  timestamps.
- If the totals query is rejected with HTTP 400, the app retries with a
  cost-only query and shows a "Limited metrics" notice.
- Model rows request cost, input tokens, output tokens, total tokens, and
  observation count in one grouped query. If that fails, the app retries with
  a cost-only query so the list still shows names and costs.
- Latest activity uses
  `GET {host}/api/public/v2/observations?fields=core&limit=1` over the last
  seven days, and reads only the observation's `startTime`.
- If a v2 endpoint returns 404, the app retries the older
  `/api/public/metrics` and `/api/public/observations` paths used by
  self-hosted Langfuse v3.

### Refresh schedule

- Totals refresh at launch, on the selected interval, after you save
  settings, after the Mac wakes, and when you press **Refresh**.
- The model, error-level, and seven-day breakdowns refresh at most every four
  hours, plus on launch, manual refresh, save, and shortly after local midnight.
- A new refresh cancels one still in flight, and a section that fails keeps its
  last successful values.
- An HTTP 429 response pauses automatic refreshes until the `Retry-After` time,
  or for 15 minutes if none is given. Metrics and latest activity are paused
  separately.

At the default 30-minute interval, the app makes roughly 66 Metrics API
requests per day (48 totals queries plus six breakdown runs of three queries
each), plus about 48 latest-activity requests. Shorter intervals use
proportionally more; the Settings window notes that 1 to 15 minute intervals
may exhaust the Langfuse Cloud Hobby metrics quota.

## Privacy and security

- The secret key is stored only in the macOS Keychain. The display name, host,
  public key, and preferences are stored in the app's user defaults.
- The app does not log credentials, authorization headers, or trace content.
- All requests are `GET` requests. The app never modifies or deletes Langfuse
  data.
- On current servers, latest-activity requests ask for the `core` field group
  only, so prompts, completions, inputs, outputs, and metadata are not
  requested. The v3 fallback endpoint has no field selector and may return the
  full latest observation; the app decodes only its `startTime` and does not
  store or display anything else.
- A failed refresh never erases the last successful snapshot.
- Threshold notifications are local macOS notifications; no push service is
  involved.
- The app runs in the macOS App Sandbox with outgoing network access only.

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Build from source

Requirements:

- macOS 14 or newer
- Xcode with the Xcode 16 SDK or newer (the app uses the `openSettings` SwiftUI
  environment value)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

The Xcode project is generated from `project.yml` and is not committed.

```bash
brew install xcodegen
git clone https://github.com/WXK-AI/langfuse-menubar.git
cd langfuse-menubar
xcodegen generate
open LangfuseMenubar.xcodeproj
```

Run the `LangfuseMenubar` scheme with **⌘R**, or use the command line:

```bash
# Unit tests
xcodebuild \
  -scheme LangfuseMenubar \
  -destination 'platform=macOS' \
  test

# Release build
xcodebuild \
  -scheme LangfuseMenubar \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  build
```

To produce a universal (`arm64` and `x86_64`), ad-hoc signed ZIP with a SHA-256
checksum in `build/release/`:

```bash
VERSION=1.0.0 BUILD_NUMBER=1 scripts/package-release.sh
```

See [docs/RELEASING.md](docs/RELEASING.md) for the script's options and for
Developer ID signing and notarization.

## Project structure

```text
LangfuseMenubar/
├── LangfuseMenubarApp.swift  App entry point, menu-bar label, Settings scene
├── Models/                   Domain values (connection, metrics, menu-bar options, errors)
├── Services/                 API client, query builder, decoders, Keychain, settings,
│                             formatting, refresh planning, thresholds, launch at login
├── State/                    AppModel: refresh lifecycle and presentation state
├── Views/                    Menu-bar panel, onboarding, and Settings
└── Resources/                Info.plist, entitlements, and asset catalogs
LangfuseMenubarTests/         XCTest unit tests
scripts/                      Release packaging, signing, and notarization
docs/RELEASING.md             Release process and signing setup
Design/IconSource/            App and menu-bar icon sources
project.yml                   XcodeGen project definition
PROMPT.md                     Original product brief for the app
```

The API client, Keychain, clock, notifications, and launch-at-login integration
sit behind protocols so they can be replaced in tests. The test suite covers URL
normalization, authentication, date ranges, metric queries, response decoding,
error mapping, the refresh lifecycle, rate limits, thresholds, and formatting.

## Releases

| Channel | Trigger | Result |
|---|---|---|
| Latest development build | Every push to `main` | Updates the public `continuous` prerelease, which has a stable download URL |
| Versioned release | Pushing a `vX.Y.Z` tag | Public GitHub Release (marked as a prerelease when ad-hoc signed) |
| Manual package | **Actions → Release → Run workflow** on a branch other than `main` | Workflow artifact, and optionally a GitHub Release |

Every release run regenerates the Xcode project, runs the tests, builds a
universal app, verifies its signature, and uploads a ZIP with a SHA-256
checksum. When the Apple signing secrets are configured, the same run signs
with Developer ID, notarizes and staples the app, and publishes that build
instead. See [docs/RELEASING.md](docs/RELEASING.md) for setup and the release
checklist, and [CHANGELOG.md](CHANGELOG.md) for release history.

## Troubleshooting

**The app doesn't appear in the menu bar.** Quit any older copy, open
`/Applications/LangfuseMenubar.app`, and check whether macOS has hidden
menu-bar items for lack of space. The app intentionally has no Dock icon.

**Settings doesn't open.** Open the panel and choose the gear button, or press
**⌘,**. The app appears in the Dock while Settings is open.

**"API endpoint not found."** Enter only the Langfuse base URL, for example
`http://127.0.0.1:3000`, without `/api/public`.

**"HTTPS is required except for localhost / loopback."** Use an `https://` URL
for any host other than `localhost`, `127.0.0.1`, or `::1`.

**"Rate limited — retrying later."** Automatic refreshes resume on their own
once the pause ends. Choose a longer refresh interval if this happens often.

**Keychain keeps asking for permission.** Use a consistently signed build and
choose **Always Allow** when macOS asks for access to the app's Keychain item.
Rebuilding with changing ad-hoc signatures can make macOS ask again.

## Contributing

Issues and focused pull requests are welcome. Please read
[CONTRIBUTING.md](CONTRIBUTING.md) first, and never include real Langfuse
credentials or trace content in an issue or test fixture.

## Disclaimer

Langfuse Menubar is an independent community project and is not affiliated
with or endorsed by Langfuse. The compact menu-bar design is inspired by
[CodexBar](https://github.com/steipete/CodexBar).

## License

Langfuse Menubar is available under the [MIT License](LICENSE).
