# Changelog

All notable user-facing changes to Langfuse Menubar are documented here.

The project follows [Semantic Versioning](https://semver.org/).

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
