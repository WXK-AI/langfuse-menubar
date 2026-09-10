# Shared Insights contract v1

This is the boundary between Kimi K3's UI and GLM 5.3's backend. `insights-v1.schema.json` is the machine-readable shape; `fixtures/` contains entirely fictional examples. This is a presentation/query contract, not the internal event ledger or a provider's native API schema.

**Flow**

The UI submits an `InsightsQuery` (period, reporting timezone, source/account/tool filters, metric). A mockable backend provider publishes a complete immutable `InsightsSnapshot` for that query. Tag responses with a query revision so a slower earlier filter request cannot replace a later one. Provide separate commands for refresh and user-started connection setup. Backend owns aggregation, deduplication, capability checks, eligibility, and freshness; UI owns formatting and interaction.

**Snapshot fields**

| Field | Meaning |
| --- | --- |
| `schemaVersion` | Exactly 1; negotiate/reject unsupported major versions |
| `mode` | `live` or `demo`; demo data is visibly labeled |
| `generatedAt` | UTC publication time, not proof every source just refreshed |
| `query` | Inclusive local date range, IANA reporting timezone, source IDs, selected metric |
| `sources` | Tool/provider/account mapping, connection state, capabilities, collection coverage, last success |
| `cards` | Backend-computed summary measures and coverage; optional unsupported values stay null |
| `heatmap` | Explicit calendar dates with numeric/null values, coverage, and contributing source IDs |
| `trend` | Daily series for the same metric/query; full dates rather than weekday-only identifiers |
| `breakdowns` | Attribution tables, separately labeled completeness; never added to the overall total again |
| `quotaAccounts` | Unique provider/account quota groups with their independently reported windows |
| `insights` | Evidence-based observations tied to sources; distinguish measured and estimated |

**Units and unknowns**

- A measure has a `value` or null, `unit`, `basis`, and `coverage`. JSON numbers must be finite. Integer token/activity counts must remain nonnegative safe integers; retain larger upstream counts safely internally and expose an agreed future representation before exceeding the contract.
- Units include tokens, requests, turns, sessions, active days, percent, USD/CNY/EUR. Only aggregate like units with compatible scope. UI abbreviations never change stored values.
- Basis distinguishes reported/observed data, estimates, and unavailable data. Currency basis distinguishes observed API cost, provider-billed amounts, and API-equivalent estimates; the schema uses a general basis field and the card/metric label must retain the money distinction. Do not label an API-equivalent estimate as money actually spent.
- `coverage: complete` means all expected inputs within this query's time scope are accounted for, not all future usage. The current day may be partial. `partial` values are known contributions with incomplete coverage; `unavailable` requires null.
- Missing history and a measured zero are different. Backfilled sources report their real coverage; never synthesize 12 months of zero values before tracking begins.

**Source identity and overlap**

`source.id` identifies a connector instance. `harnessId`, `providerId`, and `accountId` are separate opaque identifiers. A source may not provide all three; nullable fields remain null. `overlapPolicy` is `primary`, `supplemental`, or `unresolved`; only already-resolved primary measures enter a combined total. Supplemental data can enrich attribution without increasing the authoritative total. The UI displays a coverage explanation for unresolved overlap.

The backend ledger additionally needs stable event identity, source-native keys, measurement scope, credential/connection revision, original temporal bounds, source schema version, and import checkpoints. Those internal fields are not an invitation to put credentials or personal file paths in the presentation payload.

**Heatmap and trend semantics**

- Query `startDay`/`endDay` are inclusive date strings in `timeZone`. Arrays cover the requested dates in order. Future dates are outside the query or separately disabled by the UI.
- A cell's source list identifies the data that contributes to its value. Days that are unknown for all selected sources have value null and unavailable coverage.
- Partial cells must not imply absence in missing sources. Streaks require known activity/inactivity coverage; do not infer a broken streak from unknown data.
- The heatmap and trend use the selected metric and unit. Breakdowns of that metric are compatible partitions/partial attribution, not additional usage. Different-metric insight cards carry their own units and scope in their label.
- Do not combine a source-defined day with a local day unless underlying events permit reaggregation or original bucket semantics match. Such a source should have a separate query/view and explanatory coverage note.

**Quota semantics**

- One quota account can be shared by several harnesses. `bucketScopeId` is the provider/account/native limit-group identity. Window IDs and labels come from normalized source data; durations are optional.
- `usedPercent` is authoritative when supplied by the provider, or calculated only from valid same-window native used/limit values. It may exceed 100; clamp only the drawn bar, not the reported value. UI remaining = max(0, 100 − usedPercent) when usedPercent is known.
- `resetAt`, `observedAt`, and `staleAfter` are separate. Null reset means unavailable. An expired reset does not mean automatic refresh/refill; render a stale/rechecking state until the source confirms.
- Origin is `push`, `poll`, `session`, or `manual`. A fresh session observation is not proof that changes in other sessions have since been observed.
- Absolute credits/wallet balances can later be added as a separate monetary measure; do not put their values into quota percentages. Never merge currencies or shared wallets twice.

**Fixture and validation rules**

The schema validates structural types. Tests must additionally enforce date ordering/calendar coverage, unique source IDs, valid source references, like-unit aggregation, no unresolved source in combined totals, valid IANA zones, null/coverage consistency, quota observed/reset freshness, and consistency between cards/trend/heatmap.

The complete fixture is a fictional 182-day token dataset with a stable source and two independent account windows. The partial fixture deliberately includes unavailable days and unavailable quota windows. The disconnected fixture has no fabricated history or limit values. Use them to build views; do not ship them as fallback production values.

For deterministic previews, inject a demo clock fixed to `generatedAt`; otherwise these fixed-date fixtures will eventually render every quota as stale. Production uses the real injected clock. Tool/account filter selections resolve to the appropriate `query.sourceIds` in v1; richer dimension filters require a coordinated contract extension.

Validation on September 10, 2026: all three payloads passed Draft 2020-12 JSON Schema validation, date-continuity/timezone checks, source-reference checks, null/coverage checks, and card/heatmap/trend/breakdown consistency checks. This validates the handoff fixtures, not an application implementation or live provider connection.

**Coordination rule**

Any breaking change requires a new schema version plus updated fixtures and both Swift implementations. Kimi should not adapt to raw provider payloads in views; GLM should not add provider-specific view branches to the data layer. Agree on this contract before parallel implementation begins.
