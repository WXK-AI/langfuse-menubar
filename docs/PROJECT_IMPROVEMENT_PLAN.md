# Project improvement plan

Reviewed September 7, 2026 · source revision `b52deba`

**Recommendation:** fix snapshot correctness and quota handling first, improve the clarity of the existing interface next, then separate state responsibilities before adding multiple projects. The native, direct-to-Langfuse architecture is appropriate for this utility. Its main scaling constraints are shared API quotas, repeated compatibility requests, and state coupling.

**Scope and confidence**

Reviewed application state, views, domain models, networking, decoding, scheduling, persistence, notifications, system integrations, test coverage, project configuration, README, and GitHub workflows. Findings below distinguish code-confirmed behavior from improvements that require profiling or API contract verification. This is a source-based UI review; no live visual, VoiceOver, battery, or server-load measurements were taken.

The repository contains 213 `func test` declarations, including mock protocol implementations; that count is an inventory signal, not a passing-test count. The local Xcode test attempt and file-access limitations are recorded at the end. Release scripts were present but their contents were unavailable during review because local reads stalled on files marked `dataless`.

**What is already working well**

- Server-side aggregation, bounded result limits, and a five-model display keep client data volume small even when the source project has many observations.
- Required totals precede optional requests; optional queries run concurrently with shorter timeouts.
- Generation checks protect state from superseded refresh results. Per-section timestamps and merge flags provide a useful starting point for more precise freshness handling.
- Keychain writes happen before settings commits; secrets are cached for the session to avoid repeated authorization prompts.
- URL normalization, finite metric decoding, rate-limit parsing, date calculations, and threshold transitions have dedicated tests.
- Native controls, keyboard shortcuts, accessibility labels, a compact cost summary, and distinct error states are already present.
- CI includes tests and a universal Release build; release automation supports signing and notarization.

**Priority and effort guide**

P1 = address before expanding usage or features. P2 = next development cycle. P3 = conditional expansion. Effort is a rough engineering estimate including focused tests: S = up to one day, M = two to three days, L = four to seven days. Estimates depend on API compatibility findings and are not measured delivery times.

| Order | Work package | Focus | Priority | Effort | Depends on |
| --- | --- | --- | --- | --- | --- |
| 1 | Isolate snapshots by connection and reporting day | Correctness, future scalability | P1 | M | — |
| 2 | Keep error-rate numerator and denominator together | Trustworthy health and alerts | P1 | M | 1 |
| 3 | Preserve successful sections when another is rate limited | Reliability, efficiency | P1 | M | 1 |
| 4 | Remove content-bearing activity fallback | Privacy, payload efficiency | P1 | S | — |
| 5 | Introduce per-section scheduling and request budgets | API scalability, battery | P1 | L | 2, 3 |
| 6 | Make freshness and recovery visible | UI/UX | P2 | M | 1–3 |
| 7 | Make settings and onboarding predictable | UI/UX, redundant requests | P2 | M | 1 |
| 8 | Split state and presentation responsibilities | Maintainability | P2 | L | Behavior tests for 1–7 |
| 9 | Harden notification delivery and time handling | Reliability | P2 | M | 1, 2, 8 |
| 10 | Add visual checks, profiling, and reproducible builds | Quality, efficiency | P2 | M | Start baseline now |
| 11 | Add multiple projects only with quota-aware scheduling | Product scalability | P3 | L+ | 1, 5, 8 |

**1. Isolate snapshots by connection and reporting day**

Evidence: `LangfuseMenubar/State/AppModel.swift:419` changes the active connection and refreshes without resetting the previous snapshot, pause state, or active alerts. `LangfuseMenubar/Services/DailyMetricsAssembler.swift:98` retains previous secondary sections on failure. The snapshot records a host but has no enforced project/day identity during merging.

Impact: after changing keys or hosts, a failed refresh can leave project A's values beneath project B's display name. If new totals succeed but model or level queries fail, the new project can inherit the old project's secondary data. At midnight, yesterday's levels/models can similarly survive into today's display. Generation cancellation prevents late writes, but does not remove data already applied.

Plan:

- Define a query context containing connection ID, normalized host, public-key identity, reporting time zone, reporting-day bounds, and a credential revision. Never use the secret itself as a persisted cache key.
- Permit section merges only within compatible contexts. Reset or explicitly archive old-day data when the reporting day changes; never present it as today.
- On connection identity changes, clear active display state and re-scope alerts and rate-limit state. Preserve same-organization pauses when that relationship is known.
- Distinguish connection edits from display-name or warning edits so ordinary preference saves do not invalidate the entire data session.

Done when: tests cover A → B with failed totals, A → B with partial success, midnight while offline, midnight with failed levels, and timezone changes. No section from a different project/day appears as current.

**2. Keep error-rate numerator and denominator together**

Evidence: `DailyMetrics.swift:112` divides `errorCount` by `observationCount`. Totals refresh every 1–30 minutes while error counts belong to the four-hour breakdown. The merge explicitly preserves the older error count.

Impact: ten errors out of 100 observations can become a displayed 1% when totals reach 1,000, even though the new error count was never fetched. This can incorrectly clear a warning. Across midnight the mismatch can even produce a rate above 100%.

Plan: store a health sample with error count, total observation count, query window, and timestamp from the same level-count response. Derive the denominator by summing the complete level groups after validating the API's grouping/truncation behavior. If that contract is unsuitable, fetch both values on one aligned cadence. Show the health sample's age and evaluate alerts only against that sample. Do not treat missing health data as recovery.

Done when: totals-only updates cannot change error rate; incomplete/malformed level rows cannot manufacture zero errors; stale or unavailable health does not clear a confirmed breach. Add explicit 10/100 → totals-only 1,000 regression coverage.

**3. Preserve successful sections when another is rate limited**

Evidence: `LangfuseAPIClient.swift:191` throws if any optional result is rate limited, discarding already successful totals and other sections. Existing tests such as `testSparkline429RethrowsRateLimited` assert this behavior. The UI also waits for optional requests, and possibly the extra models fallback, before receiving totals.

Plan: return typed per-section outcomes carrying values, timestamps, failures, and bucket pause information. Apply successful totals promptly, retain successful optional sections, and pause subsequent requests in the affected bucket. Required-total failures must still be reported. Keep cancellation as cancellation throughout optional operations.

Done when: totals + models success + chart 429 still updates totals and models, preserves the previous chart with a visible stale state, and honors `Retry-After`. Delayed secondary responses do not hold back the primary cost display. Update existing tests to assert the new contract.

**4. Remove the content-bearing activity fallback**

Evidence: `LangfuseAPIClient.swift:279` falls back from v2 core-only observations to the legacy endpoint with no field selector. Ignoring fields in the decoder does not prevent those fields from arriving in the HTTP response. The README says prompt/completion content is never fetched.

Langfuse documents that v1 returns complete rows including input/output and metadata, while v2 supports field selection. [Official Observations API documentation](https://langfuse.com/docs/api-and-data-platform/features/observations-api).

Plan: when core-only activity retrieval is unavailable, show “Activity unavailable on this server” and keep aggregate metrics functional. Remove the automatic legacy activity request to preserve the existing privacy promise. Add a compatibility test asserting that no content-bearing fallback request is issued.

Done when: the privacy statement is true for every supported request path, including older self-hosted instances; activity remains optional and does not block the dashboard.

**5. Introduce per-section scheduling and request budgets**

Evidence: `DailyMetrics.swift:39` uses the minimum available section timestamp as one gate for the whole breakdown pack. A section with an old successful timestamp can cause every later timer tick to refetch all three sections while it keeps failing. A never-successful section is excluded by `compactMap`, so another section's success can defer its next attempt for four hours. `LangfuseAPIClient.swift:205` also retries the cost-only models query after any nil result, including timeout, 5xx, or malformed data; v2/legacy and full/cost-only capabilities are rediscovered repeatedly.

Baseline arithmetic for one continuously running, healthy modern-server client:

| Totals interval | Totals/day | Breakdown/day: 6 × 3 | Metrics/day | Activity/day |
| --- | ---: | ---: | ---: | ---: |
| 30 minutes | 48 | 18 | 66 | 48 |
| 15 minutes | 96 | 18 | 114 | 96 |
| 5 minutes | 288 | 18 | 306 | 288 |
| 1 minute | 1,440 | 18 | 1,458 | 1,440 |

These are steady-state estimates, not caps. Launches, wake events, midnight refreshes, tests of credentials, manual refreshes, failures, and compatibility retries add requests. Each normal manual full refresh adds four Metrics requests plus activity if permitted.

Langfuse currently documents a Hobby Metrics v2 allowance of 100/day shared across an organization. Two default clients therefore estimate 132 Metrics requests/day before extras. Reset windows start with the first request, not calendar midnight; `Retry-After` governs pauses. [Official API limits](https://langfuse.com/faq/all/api-limits).

Plan:

- Track `lastSuccess`, `lastAttempt`, `nextEligibleAttempt`, failure count, and capability per section. Request only due sections.
- Cache endpoint and query capabilities by connection context with an expiry/re-probe policy. Restrict compatibility fallback to confirmed unsupported-query responses; propagate cancellation and preserve failure classification.
- Coalesce simultaneous wake/timer/manual triggers. Let a current refresh finish unless its context is obsolete; queue at most one additional refresh if needed. Add bounded retry backoff and jitter for transient failures.
- Honor bucket pauses for manual refresh and connection tests too; display the next eligible time rather than encouraging repeated requests.
- Add a request-budget setting/preset and an estimated daily request count beside the interval. Include headroom for manual use and other clients. A single desktop can estimate its own usage, not know organization-wide remaining quota without server evidence.
- Offer slower cadences when a shared organization budget needs them. Keep alert freshness explicit when reducing polling. Fetch expensive optional details on visibility or an independent due schedule, without silently degrading enabled alerts.
- Optionally persist a small, versioned aggregate snapshot and pause deadlines for restart continuity, keyed by context and clearly labeled cached. Bound retention and provide “Clear local data.”

Done when: a deterministic 24-hour scheduler simulation verifies request budgets for healthy, old-server, repeated-5xx, partial-failure, sleep/wake, restart, and manual-refresh scenarios. Healthy sections are not repeatedly refetched because another failed; no requests occur before an authoritative bucket deadline.

**6. Make freshness and recovery visible**

Evidence: the 320-point popover is one unbounded `VStack` (`PopoverView.swift:18`), with optional notices and model rows increasing height. The footer exposes total refresh time but not the already-stored section timestamps. Errors are suppressed behind the status tooltip when stale values exist (`:87`). Empty chart/model sections disappear, and chart details rely on hover (`:344`).

Plan:

- Keep the cost summary and main actions visible; place variable-height details in a scrollable area capped to the available screen. Verify actual layout before choosing a new width.
- Use one primary connection/recovery notice with an appropriate action: “Fix credentials,” “Retry at 16:30,” or “Open settings.” Keep the reason for stale data visible.
- Show independent ages for health, models, chart, and activity. Distinguish empty, never fetched, unsupported, failed, and cached states.
- Add a compact stale/offline cue to the menu-bar label, including accessible status text. Currently a stale cost can look healthy until the panel is opened, and icon-only mode omits threshold indicators.
- Update relative time using a low-frequency, visibility-scoped timeline. Ordinary computed strings do not advance while the view sits unchanged; avoid a permanent second-by-second app timer.
- Label the comparison “vs yesterday's full day,” or implement the more expensive same-time-yesterday comparison deliberately. Today-so-far and yesterday-total currently have different durations (`:228`).
- Label the warning amount “Daily budget” or “Warning threshold”; “Daily limit” can imply enforcement that this read-only app does not provide.
- Add keyboard-focusable day selection, full model-name help, readable target captions, and larger effective button hit areas. Existing chart accessibility summaries are worth retaining.
- Distinguish unknown chart values from zero-height bars, and label a seven-day sum as partial if any returned day is unknown. Explain that model bars are relative to the largest model; they currently do not represent share of total spend.

Done when: screenshot and manual keyboard/VoiceOver checks cover light/dark, increased contrast, long names, very large values, five models with usage, all notices, unavailable sections, and small screen height. All primary actions remain reachable and each value's age is discoverable.

**7. Make settings and onboarding predictable**

Evidence: `SettingsView.swift` mixes immediately persisted toggles/pickers with connection and threshold fields that need Save. `AppModel.swift:484` launches connection testing without a draft-version guard; an older test can report success after fields were edited. Every Save rewrites Keychain and forces a full data refresh, even for a threshold-only change. Keychain read failures are swallowed during startup and become missing-credential symptoms.

Plan:

- Separate “Connection” with explicit Save/Cancel from clearly labeled autosaved preferences, or use one consistent draft-and-apply interaction.
- Share one connection form across onboarding and settings. Add EU/US/self-hosted presets, inline validation, a clear route to obtaining keys, and field-focused errors.
- Model test state as a typed enum bound to the exact tested draft revision; cancel or invalidate the result when fields change. Avoid parsing message prefixes to select success colors.
- Save only changed values. Avoid a Keychain write for unchanged credentials and avoid fetching analytics merely to update warning thresholds or the display name.
- Distinguish unavailable/denied Keychain access from absent credentials, with a retry action. Add a deliberate disconnect flow that removes this connection's secret and cached data.
- Remove internal-storage and implementation terminology from user help text. Show notification permission status and a route to system settings.

Done when: editing a host during a test cannot leave a green success result for the new host; reopening/canceling settings has explicit draft behavior; threshold-only saves issue no analytics request or credential write; onboarding failure preserves entered fields.

**8. Split state and presentation responsibilities**

Evidence: `AppModel.swift` is 1,066 lines and `PopoverView.swift` is 1,065 lines. The model owns credentials, form drafts, scheduling, networking coordination, system integration, notifications, and formatting. Every draft change publishes through the same `ObservableObject` used by the dashboard. The exact redraw cost has not been profiled.

Target responsibility map:

```mermaid
flowchart TD
    UI[Popover and menu-bar views] --> VM[Dashboard presentation state]
    Form[Connection and settings forms] --> Editor[Settings editor]
    Editor --> Store[Connection and preference storage]
    VM --> Refresh[Refresh coordinator]
    Store --> Refresh
    Refresh --> Planner[Per-section scheduler and budget]
    Refresh --> API[API transport and capabilities]
    API --> Results[Typed section outcomes]
    Results --> Cache[Context-scoped snapshot store]
    Cache --> VM
    Cache --> Alerts[Threshold notification coordinator]
```

Plan: extract a settings editor first, then refresh coordination and notifications. Keep the main-actor presentation model small and publish snapshots atomically. Use protocol seams for real replaceable services; the existing settings protocol needs load/save operations if AppModel is to depend on it instead of concrete `SettingsStore`. Separate transport outcomes from stored domain values rather than attaching transient success flags to long-lived metrics. Extract views for history, health, model rows, notices, and footer, with fixture inputs for previews.

Use explicit actor isolation for mutable coordination; keep decoding off the main actor and measure before optimizing formatters or small arrays. Introduce strict-concurrency diagnostics incrementally and audit existing `@unchecked Sendable` assumptions. Preserve the public behavior with focused tests during each extraction.

Done when: changing a draft does not publish dashboard state; scheduler tests require no AppKit; one failed section is represented without Boolean/optional flag combinations; small views can render from fictional fixtures without real credentials.

**9. Harden notifications and reporting-time semantics**

Notification evidence: `AppModel.swift:785` advances the active-alert set before delivery and checks generation only before awaiting authorization. Changes during that await can allow stale delivery; superseded work can also be skipped after its edge was already recorded. `ThresholdNotifier.swift:48` caches permission status for the process, so a system-settings change is not observed reliably.

Plan: serialize notification transitions, recheck connection/generation/preference after suspension points, and distinguish observed breaches from successfully delivered notifications. Make delivery outcomes observable to the coordinator. Reconcile permission on re-enable or app activation. Scope identifiers to the connection if multiple projects are added. Test disable/switch/refresh while authorization is pending, denied → granted without restart, and stale health without false recovery.

Time-contract verification: `MetricsQueryBuilder.swift` requests daily buckets without an explicit timezone; `DailyMetricsAssembler.swift` converts returned timestamps to local dates. Converting a bucket label cannot convert the aggregate's underlying time window. Confirm server bucket semantics against supported versions before claiming the chart and today's total use the same local-day boundaries. If buckets are UTC, either label that explicitly or choose a supported aggregation strategy that truly matches local days, accounting for extra rows and quota. This is an API compatibility risk to verify, not a confirmed server behavior from this review.

Use one injected clock/calendar context for API windows, merge timestamps, presentation, and scheduling. Handle timezone/clock changes as well as wake and midnight. Verify UTC, Asia/Kuala_Lumpur, a negative offset, and DST transitions with observations near midnight. Also validate the latency units of the supported legacy metrics contract separately from v2.

**10. Add visual checks, profiling, and reproducible builds**

Coverage priorities are the failure combinations above, rather than more tests of trivial formatters. Existing unit tests already cover many happy paths and isolated failures, but do not establish live layout quality or large-project server performance.

Plan:

- Add a fixture/demo launch mode with no Keychain, network, or notification side effects; use it for UI snapshots and onboarding/settings interaction tests.
- Record refresh latency by section, request counts, cancellations, cache hits, response sizes, and failure class using local diagnostics with no credentials or response bodies. Make diagnostic export explicit and sanitized.
- Profile a Release build for closed-popover idle CPU, wakeups, memory, panel-open latency, slow-network responsiveness, and large allowed responses. Server aggregation cost can grow with source data even though the client response remains small; measure against a controlled large dataset.
- Proposed acceptance targets: a cached panel opens within 200 ms on a named reference Mac; one active refresh per context; stable memory across 100 open/close/refresh cycles; zero analytics traffic from purely visual preference changes. Establish baseline CPU/energy before setting a numeric regression budget.
- Align `project.yml:4` with the documented Xcode 16 SDK requirement and record the Xcode/XcodeGen versions used in CI. Scope `ENABLE_TESTABILITY` to configurations that require it, after verifying hosted tests.
- CI and Release both build/test on main pushes. Consolidate repeated steps into a shared workflow or reuse a verified same-commit artifact with explicit provenance. Preserve testing before publication.
- Keep stable identity/signing and a clean-Mac installation check in release readiness. Verify Intel and Apple-silicon distribution paths and supported macOS versions. An in-app update check is a later usability improvement, after reliable release identity and packaging.

Done when: each correctness regression has a targeted test, the UI fixture matrix is reviewable, request simulations enforce budgets, and performance claims include the machine/configuration and measured baseline.

**11. Conditional multi-project expansion**

Current storage supports one connection. Build the context and scheduling boundaries now, but implement multiple projects only when there is a clear use case.

Then add a versioned connection collection, separate Keychain accounts, per-project snapshots and warning preferences, an active-project selector, and bounded concurrency. Poll the active project according to its budget; refresh inactive projects less often or on demand unless background alerts explicitly require otherwise. Group shared quotas by known organization membership, not just by hostname or public key. A host alone does not identify an organization.

If many teammates must see frequently refreshed data from the same organization, assess a shared aggregate cache service as a separate product/infrastructure decision. It can reduce duplicate polling but adds hosting, authentication, retention, and operational responsibilities; it should follow measured multi-client demand.

Done when: migration preserves the existing connection and secret, switching projects cannot cross-contaminate values or alerts, and a multi-project/multi-client budget simulation documents the expected request load.

**Suggested delivery sequence**

1. Correctness release: packages 1–4 plus the regression fixtures that demonstrate them.
2. Efficiency release: package 5 and request-count diagnostics; publish measured request estimates in settings and README.
3. UX release: packages 6–7 with visual/keyboard checks; use the component extractions from package 8 where needed.
4. Maintainability release: complete packages 8–10, including time-contract verification and profiling.
5. Expansion decision: evaluate package 11 against actual user demand and shared-quota measurements.

Each release should remain a set of small reviewable changes. The first implementation change should isolate connection/day snapshots and prove it with failure-path tests; that protects every later cache, refresh, and multi-project improvement.

**Validation record**

- Source review performed against the initially clean working tree at `b52deba`; only this plan is intended as a repository change.
- Local test attempt: `xcodebuild -scheme LangfuseMenubar -destination 'platform=macOS' -derivedDataPath /tmp/langfuse-project-review-derived -resultBundlePath /tmp/langfuse-project-review-tests.xcresult CODE_SIGNING_ALLOWED=NO test`.
- The test attempt was stopped after more than five minutes without reaching compilation or emitting test results. Reads of the two release scripts stalled; macOS reported those files as `compressed,dataless`. A Git-based temporary-source fallback also stalled. The review's stalled processes were stopped. These are local validation limitations, not established project build failures.
- No passing-test count, measured performance result, live API validation, signed-build validation, or visual/accessibility pass is claimed. Re-run tests after local file availability/toolchain startup is resolved.
- External API facts were checked against current official Langfuse documentation on the review date. Latency is documented in milliseconds for v2 in the [official metrics schema](https://github.com/langfuse/langfuse/blob/main/fern/apis/server/definition/metrics.yml); no v2 unit-conversion change is proposed.
