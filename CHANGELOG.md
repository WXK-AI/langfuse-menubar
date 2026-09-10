# Changelog

All notable user-facing changes to Langfuse Menubar are documented here.

The project follows [Semantic Versioning](https://semver.org/).

## Unreleased

### Correctness and reliability

- Snapshots are now scoped to a query context (connection, normalized host,
  public key, time zone, local reporting day, and credential revision).
  Changing any of them resets the display instead of letting one project or
  day's values appear under another.
- The error rate is computed from a paired health sample: errors and total
  observations come from the same count-by-level query, so a totals-only
  refresh can never move the displayed rate or clear a confirmed breach, and a
  malformed level row can no longer manufacture zero errors.
- Metric sections (totals, top models, error levels, seven-day history) fetch
  independently. A section that is rate limited or fails no longer discards
  the sections that succeeded, and each failed section retries on its own
  bounded backoff without refetching healthy siblings early.
- Removed the content-bearing legacy activity fallback. On servers without the
  core-only observations endpoint, activity is reported as unavailable; the
  app never issues a request that returns prompt, completion, input, output,
  or metadata content.

### Efficiency

- Per-section scheduling with cadence, retry backoff, and authoritative
  `Retry-After` pauses per section, persisted across restarts (timestamps
  only, never metric values).
- New request-budget presets (Conservative / Balanced / Generous) with an
  estimated steady-state requests/day readout so a Mac can stay within a
  shared organization allowance.
- Endpoint capabilities (Metrics v2 vs legacy, core-only activity) are cached
  per connection instead of being rediscovered on every fetch.

### Interface

- The popover keeps the cost summary and actions visible and scrolls the
  variable-height details within the available screen.
- Per-section freshness ages, a compact stale/rate-limited cue in the menu-bar
  label, notice actions ("Fix credentials", "Retry at …"), a "Daily budget"
  label (instead of "Daily limit"), a "vs yesterday's full day" comparison
  label, unknown-vs-zero chart days, partial seven-day totals, and model bars
  labeled as relative to the largest model.
- Settings gains a shared connection form, EU/US host presets, a typed
  connection-test state bound to the tested draft revision, notification
  permission status with a route to System Settings, a Keychain-access retry,
  and a deliberate Disconnect flow. Saving now writes only changed values —
  threshold-only saves issue no analytics request or Keychain write.
- New `-fixture <name>` launch mode renders the UI with demo data and no
  Keychain, network, notification, or launch-at-login side effects.

## 1.0.0 — 2026-07-27

### Highlights

- Native macOS 14+ menu-bar monitoring for Langfuse Cloud and self-hosted
  instances.
- Compact CodexBar-inspired panel with today's cost, tokens, observations,
  average and P95 latency, error health, and freshness information.
- Seven-day cost trend, yesterday comparison, daily budget progress, and up to
  five models ranked by cost.
- Per-model input tokens, output tokens, total-token fallback, and observation
  counts, with compatibility fallback for older self-hosted Langfuse servers.
- Keychain-backed secret storage, strict URL normalization, read-only API
  access, and no prompt, completion, trace-input, or trace-output collection.
- Configurable refresh intervals, menu-bar metric, currency presentation,
  launch at login, warning thresholds, and native threshold notifications.
- Resilient loading, empty, stale, offline, malformed-response, authentication,
  unsupported-version, and rate-limit states.
- Universal Apple silicon and Intel packaging with automated GitHub Actions
  testing, checksums, releases, and optional Developer ID notarization.
