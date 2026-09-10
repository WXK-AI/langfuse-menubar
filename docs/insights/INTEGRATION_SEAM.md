# Insights UI ↔ backend integration seam

Prepared September 10, 2026. This note is the handoff contract between the
UI work on `codex/insights-ui` and GLM 5.3's backend on `codex/insights-backend`.
It describes exactly what the UI consumes, what is currently mocked, and what
the production provider must supply. It does **not** change the shared schema
or fixtures.

## What the UI renders

The Insights window and the menu-bar popover are driven entirely by a single
immutable snapshot value plus user queries. The UI never calls a network,
reads credentials, computes quota consumption from token counts, deduplicates,
or touches provider payloads directly. All of that is the backend's job.

## The seam

```swift
@MainActor
protocol InsightsProviding: AnyObject {
    var snapshot: InsightsPreviewSnapshot? { get }   // nil before first load
    func load(query: InsightsPreviewQuery) async     // must ignore stale completions
    func refresh() async                              // backend enforces eligibility
    var isLoading: Bool { get }
}
```

`InsightsViewModel` owns all presentation state: reporting period (3/6/12
months), metric (tokens/requests/turns/sessions), source filter, selected day,
quota sorting, and the reporting time zone. It builds an `InsightsPreviewQuery`
and applies whatever snapshot the provider publishes.

**UI filtering → query mapping.** The UI expresses filters only as a
`query.sourceIds` set plus a metric and a date range. Source → harness /
provider / account resolution is the backend's responsibility (v1 of the
contract resolves filters to `sourceIds`; richer dimension filters would need
a coordinated schema extension).

## Temporary types (to be replaced)

Until GLM ships production Swift DTOs under `Models/Insights/`, the UI binds
to temporary types under `Views/Insights/PreviewSupport/`:

- `InsightsPreviewSnapshot`, `InsightsPreviewQuery`, `InsightsPreviewSource`,
  `InsightsPreviewCard`, `InsightsPreviewDay`, `InsightsPreviewHeatmap`,
  `InsightsPreviewTrend`, `InsightsPreviewBreakdown`, `InsightsPreviewQuotaAccount`,
  `InsightsPreviewQuotaWindow`, `InsightsPreviewInsight`, and their enums
  (`…Measure/Basis/Coverage/Unit/SourceState/Capability/OverlapPolicy/QuotaState/
  QuotaOrigin/InsightBasis`).

These decode `docs/insights/insights-v1.schema.json` **exactly**. The
`InsightsPreview` prefix marks them as preview-owned so no view treats them as
the production model. At integration:

1. Replace `InsightsPreviewSnapshot` (and friends) with GLM's `InsightsSnapshot`
   DTOs — the field shapes are identical, so this is a rename-level swap.
2. Provide a production `InsightsProviding` that publishes `InsightsSnapshot`.
3. Delete `Views/Insights/PreviewSupport/InsightsPreviewDTOs.swift` and
   `DemoInsightsProvider.swift` (or keep the demo provider as a debug/QA tool
   fed from fixtures — it stays clearly labeled `mode: demo`).

## What the production provider must guarantee

These behaviors are relied on by the UI and verified by its tests:

- **Version gating.** `schemaVersion == 1` is required; anything else is
  rejected with a negotiable error before decoding (never a confusing
  `keyNotFound`).
- **Stale-query safety.** `load` is tagged by the view model with a revision;
  a slower earlier response must not overwrite a later one.
- **Unknown ≠ zero.** Days with no recorded history carry `value: null` and
  `coverage: unavailable`. Unsupported cards/metrics stay null with
  `basis/coverage: unavailable`. The UI never fabricates a zero.
- **Quotas stay independent.** `quotaAccounts[].windows[]` are rendered per
  account, per window. `usedPercent` is authoritative when supplied (it may
  exceed 100 — the bar clamps, the text does not). `resetAt` in the past with
  no fresher observation renders a stale/unconfirmed state, never an assumed
  refill. No combined percentage is ever produced.
- **Money basis is preserved.** `observedApiCost`, `providerBilled`, and
  `apiEquivalentEstimate` render as distinct labels; an estimate is never
  shown as money actually spent.
- **Freshness is explicit.** `observedAt` / `staleAfter` / `origin`
  (push/poll/session/manual) drive the freshness text and stale treatment.
- **Demo stays labeled.** Anything with `mode: demo` is visibly labeled;
  the UI pins a deterministic clock to `generatedAt` for stable previews.
- **Refresh honors eligibility.** `refresh()` is a user request; the backend
  decides whether a source may actually refresh (rate-limit resume, etc.).

## Currently mocked behavior

- `DemoInsightsProvider` decodes the three contract fixtures and **slices**
  them by period/metric/source to answer queries. Slicing narrows the range
  and recomputes the period card over known days; it never invents values. A
  source that can't supply a metric yields null (unknown) days, not zeros.
- The popover's Langfuse hero/quick-stats/models sections are empty in the
  demo because no Langfuse connection is configured in fixture mode; they
  render real values in production via the existing `AppModel`.

## Proposed contract changes

**Cache token metrics (optional extension).** The current `breakdown` row and
`measure` carry a single value, and the Langfuse `ModelCost` model has
`inputTokens` / `outputTokens` / `totalTokens` / `observationCount` but no
cache fields. To show cache-read / cache-creation tokens and a cache-hit rate,
the contract and the backend model would each need an optional extension:

- `breakdown.rows[]`: optional `inputTokens`, `outputTokens`, `cacheReadTokens`,
  `cacheCreationTokens` (all nullable; only aggregated like-units).
- The backend model/provider adapters populate them where the source reports
  them (e.g. Anthropic prompt-caching); the UI renders them as a detail line
  and a derived cache-hit share only when present, never as a fabricated zero.

This is a **backward-compatible optional addition**, not a breaking change;
the UI treats absent fields as "not reported". No other contract changes are
required — everything else the UI renders fits v1.

## Open items for GLM

- Production Swift DTOs matching `insights-v1.schema.json` (the UI will adopt
  them in place of the `InsightsPreview*` types).
- A production `InsightsProviding` implementation wired into
  `LangfuseMenubarApp.makeInsightsViewModel` (currently returns a
  `DemoInsightsProvider`).
- Real source capability/connection state so the metric picker, source
  filter, and Connections page reflect live connectors rather than the demo
  registry.
