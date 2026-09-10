# GLM 5.3 — backend and integrations brief

**Goal:** supply a trustworthy, efficient, extensible data layer for Kimi K3’s native Insights UI. Implement Swift domain/services and a small explicitly installed local collector/bridge only where the selected integration requires one. A public cloud backend is not a prerequisite for a single-user desktop dashboard.

**First resolve the current regressions**

Read `../FIX_REVIEW_2026-09-09.md`. Prioritize subset-fetch cancellation, unknown-capability legacy discovery, bucket-pause bypass, and midnight reconciliation while paused. Then fix compatibility fallback, malformed-section freshness, discarded successful sections, timer/preset disagreement, and notification transitions. Cover real transport and model/scheduler integration, not only preassembled mock results.

Do not expand the current 1,500+ line AppModel with every provider. Introduce dedicated services and keep its integration thin.

**Architecture**

```mermaid
flowchart LR
    A[Provider APIs and opted-in local collectors] --> B[Versioned adapters]
    B --> C[Validation and usage normalization]
    C --> D[Identity and overlap resolution]
    D --> E[Local event/aggregate store]
    E --> F[Query and rollup service]
    F --> G[InsightsSnapshot]
    G --> H[Kimi's SwiftUI views]
    B --> Q[Account-scoped quota snapshots]
    Q --> G
    R[Source scheduler and bucket pauses] --> B
```

Use actor-isolated coordination, bounded structured concurrency, cancellation by connection revision, atomic snapshot publication, and an injected clock/calendar. Treat source capabilities and their failures independently. A missing historical API must not disable an available quota API.

**Module responsibilities**

| Module | Responsibility |
| --- | --- |
| Domain | Source/harness/provider/account identity; normalized usage; coverage; account quota windows; immutable query output |
| Adapters | Langfuse, Codex App Server, Claude bridge/telemetry, Kimi local API, Pi/OMP optional imports, OMP broker, DSH; capability/version discovery |
| Storage | Schema migrations, event deduplication, aggregate upserts, checkpoints, bounded retention, deletion by connection |
| Scheduling | Due work, foreground/idle policy, shared bucket deadlines, retry backoff/jitter, coalescing |
| Query service | Timezone-safe aggregation, compatible-source selection, summaries, heatmaps, trends, attribution/coverage |
| Connections | Keychain or process-managed auth, explicit opt-in, user-selected roots/bookmarks, diagnostic state |

**Native sandbox boundary**

The current app is sandboxed and only has outgoing-network permission. It cannot assume it can read arbitrary hidden home directories or run a child that escapes the sandbox. Choose and document a supported integration boundary before implementing collectors:

- Outgoing authenticated loopback connections to an existing user-configured local service where supported.
- User-selected usage/export directories with security-scoped bookmarks and the required read-only entitlement.
- A separately installed, user-owned exporter/bridge for a CLI/runtime that needs its own normal account access. It writes a sanitized, permission-restricted export the app can read. Never imply that spawning a sandboxed subprocess grants extra filesystem access.

Do not silently install a daemon, replace an existing status line, change agent configuration, inspect credential directories, disable the app sandbox, or request full-disk access as a shortcut. Make integration setup reviewable and reversible through an explicit user action.

**Collection and privacy**

- Prefer aggregate/account APIs and metrics-only exports. Do not fetch prompts, transcripts, tool arguments/results, or session snapshots merely to populate quota cards.
- If historical usage requires a local session-file importer, make it a separate opt-in with selected roots and accurate wording: selected records may contain message text; the importer extracts usage and immediately discards content. Do not claim that no content was read. Never retain/send/log that content.
- Never crawl home folders or credential files. The app database/UI/export contains only allowlisted metrics and opaque IDs; project display names are explicitly selected/sanitized, not full personal paths.
- Keep new app-managed credentials in Keychain. Let existing official runtimes own their own login/refresh where possible; never copy session cookies or bearer tokens from their files.
- For broad local APIs such as Kimi Web, restrict the adapter to approved metadata/quota routes. Do not create/resume tasks, execute prompts, use shell/file endpoints, purchase credits, or consume reset credits.
- Prefer export-file/Unix-socket bridges. If a loopback HTTP receiver is required for telemetry, bind only to loopback, authenticate local senders, cap payload size, restrict accepted fields/content types, and expose no generic command interface.

**Data correctness rules**

1. Distinguish harness, provider, account, and instrumentation source. A Pi session using a Claude account does not create a separate subscription quota.
2. Store delta events and aggregate snapshots as different types. Upsert revised daily buckets; never append a cumulative token total as additional usage.
3. Deduplicate stable source request/message/event IDs within account/session scope. Record import checkpoints transactionally; handle retries, duplicate notifications, file truncation/rotation, partial final lines, replay, and session branches.
4. Cross-source overlap requires evidence. A Langfuse aggregate and local harness events may describe the same requests. Prefer one authoritative total per account/time scope, keep the other as supplemental attribution, and mark unresolved overlap rather than blindly summing. Similar timing/token counts are not sufficient to establish identity.
5. Normalize exclusive token categories. Source-specific input/cache conventions differ. Preserve reported totals and provenance; do not add a cached-token subset to an input total that already includes it, or reasoning-output subsets to output twice.
6. Report cost basis explicitly: observed API cost, provider-billed amount, or API-equivalent estimate. None is a subscription invoice/remaining allowance. Keep currencies separate and use decimal arithmetic for money.
7. Preserve original bucket bounds/timezone. Event-level UTC timestamps can be regrouped locally; source-day aggregates cannot be re-bucketed by relabeling. Unknown bucket timezone stays explicitly source-defined.
8. Missing/null data is unavailable. Zero is only a measured zero with coverage. Unknown dates do not reduce a streak or imply inactivity; current-period totals remain partial until appropriate.
9. Scope quotas by provider/account/native bucket identifier. Merge sparse updates field-wise; preserve observed values when a field is omitted, but honor explicit removals when the versioned source contract defines them. Do not infer full quota at reset without a new snapshot.

**Scheduling and efficiency**

- Cache/roll up daily data locally; do not issue one remote query per heatmap cell. Paginate or batch supported historical endpoints. Backfill only available history and record coverage start.
- Codex: notification-led quota updates with bounded refresh on foreground, reconnect, or stale state. Use separate slower history refreshes.
- Claude: event/status-line or telemetry-driven collection; no polling of personal account pages.
- Kimi/OMP quota: cautious active-window polling (start with 60–300 seconds, adjusted to documented/runtime limits); visibly record observation time and suppress duplicate account/bucket requests.
- Langfuse: preserve shared Metrics/general bucket accounting and avoid expanding four-hour details into per-cell requests.
- Pause/budget state is independent of displayed data: midnight and connection changes must reconcile even while networking is forbidden.
- Stop visibility-only UI timers when hidden. Continue only user-enabled collectors needed to record history/alerts. Never imply hidden means zero collection if history requires it.

Use a local store with transactional checkpoints and indexed time/account/source keys. SQLite is a suitable initial choice for incremental imports and rollups; choose a maintained access layer or the platform API deliberately. Proposed retention: 12 months of daily aggregates; short-lived normalized event records sufficient for correction/deduplication. Retain deduplication identity for the reimportable horizon or recompute scopes transactionally so pruning cannot make reimport double-count.

**Protocol between teams**

Implement Swift DTOs matching `insights-v1.schema.json`. The UI receives a complete immutable `InsightsSnapshot` plus query/refresh/connection commands through a mockable protocol. Network collection and SQLite access do not run in view bodies. A sequence/version token rejects out-of-order query responses when filters change. Keep provider-specific payloads outside the presentation contract.

**Required tests and evidence**

- Existing regression suite plus every real API-client section subset and unknown/unsupported capability route.
- Quota: multiple windows/accounts, sparse updates, missing values, used > 100, zero/unknown absolute limit, missing reset, past reset with stale state, auth changes, and shared-account tools.
- Import: identical file twice, overlapping sources, rotated/truncated file, unfinished line, duplicate durable event, provider cumulative totals, branch replay, cancellation/restart mid-transaction.
- Time: UTC, Asia/Kuala_Lumpur, a negative UTC offset, DST days, midnight while offline/paused, and source-day buckets whose zone is unknown.
- Contract: all fixtures decode; unsupported future schema versions fail visibly; invalid nonfinite/negative counts and malformed payloads never advance success timestamps.
- Privacy: rejected secret/content keys in storage/export, sanitized errors, no broad transcript/network routes, no paid inference/mutation while refreshing usage.
- Performance: report import size, elapsed time, peak memory, query latency, request count, and wakeups on a named reference Mac. Proposed warm-query goal is <200 ms for 12 months of aggregates; measure rather than claim it.

**Prompt to give GLM 5.3**

> Implement the backend for this native macOS Usage Insights feature. Read DATA_CONTRACT.md, insights-v1.schema.json, PLATFORM_SUPPORT.md, the fixtures, and ../FIX_REVIEW_2026-09-09.md first. Kimi K3 owns the UI, so expose immutable contract-compatible snapshots behind a mockable Swift protocol and keep provider collection/storage out of SwiftUI views. Fix the review's transport/scheduling regressions with production-path tests before adding sources. Build versioned adapters, account-scoped quota state, timezone-safe daily rollups, reliable deduplication, explicit source coverage, and an opt-in sandbox-compatible connection flow. Preserve the user's current edits and app identity. Never invent provider APIs, access credentials/session folders silently, double-count overlapping telemetry, derive subscription allowance from token estimates, or claim fake/live data. Implement source capabilities in the researched order, keeping unsupported features visible and graceful. Deliver schema/fixture tests, transport and integration tests, migration/import tests, request-volume evidence, and a precise list of actually supported source versions.
