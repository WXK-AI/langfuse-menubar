# Fix review — September 9, 2026

Reviewed the current working-tree changes, including new untracked Swift files, against `b52deba` and the original improvement plan. Findings are from source inspection; compilation and test execution could not be completed because validation stalled and several unchanged source files were reported by macOS as `compressed,dataless`.

**Assessment:** useful progress, but fix the transport and scheduling regressions below before treating the correctness work as complete. UI references and proposals can be gathered now; they do not depend on these fixes.

**Improvements present in the code**

- `QueryContext` and snapshot replacement prevent connection changes from retaining another connection's displayed data on the normal save path.
- `HealthSample` keeps error counts and their denominator from the same level query, removing the original mixed-cadence division.
- Activity retrieval no longer automatically requests the legacy content-bearing observations endpoint.
- Preference-only saves avoid analytics requests and unchanged-secret Keychain writes.
- Connection-test state is tied to draft revisions, and the connection form is shared.
- Per-section results, schedule records, fixture mode, a scrolling details area, and section age displays provide useful foundations.

**Findings requiring changes**

1. **P1 — Fetching a subset of secondary sections cancels the whole pass.**

   Location: `LangfuseMenubar/Services/LangfuseAPIClient.swift:389–392`, with the disabled placeholder at `:531–534`.

   Unrequested sections receive a `.cancelled` placeholder, then the cancellation loop checks every placeholder. A pass requesting totals + models, levels only, or any other nonempty proper subset of the three secondary sections therefore throws cancellation even when every actual request succeeds. This undermines the new per-section retry scheduler and discards successful values without updating schedules.

   Fix: represent “not requested” separately and only consider cancellation from requested operations. Test every section subset against the real `LangfuseAPIClient` with `URLProtocolMock`, not just the pure scheduler or a mocked completed result.

2. **P1 — A fresh capability cache prevents discovering legacy metrics support.**

   Location: `LangfuseMenubar/Services/LangfuseAPIClient.swift:245–268`.

   Production always passes a non-nil `CapabilityCache`. Its initial legacy capability is `.unknown`, whose `isUsable` is false. When v2 returns 404, `guard ... legacyUsable` rejects the legacy probe before the cache can learn that legacy is supported. Tests through the old whole-pack method pass a nil cache, which defaults `legacyUsable` to true and masks this regression. Older self-hosted servers can remain unable to connect.

   Fix: allow probing an unknown legacy endpoint, respecting its own probe deadline. Also choose the cached endpoint when totals are not requested; currently `establishedLegacy` is only set inside the totals branch. Add fresh-cache v2-404/legacy-200 and secondary-only cached-legacy tests.

3. **P1 — Manual/startup refresh bypasses authoritative pauses.**

   Location: `LangfuseMenubar/State/AppModel.swift:868–874`.

   The section eligibility filter is followed by `.union([.totals])`, so totals are requested even when their stored `nextEligibleAttempt` is in the future. Manual refresh also has no shared metrics-bucket pause guard, and launch takes the forced path. A 429 on a secondary section can therefore be bypassed by manual totals/model/level requests to the same exhausted bucket. The new “Retry now” action encourages this path.

   Related: `SectionedFetchResult.rateLimitedUntil` uses `.min()` at `Models/SectionFetchOutcome.swift:93`. When several responses require different resume times for one shared bucket, choosing the earliest deadline can resume before another active deadline expires. Only the failed section's pause is persisted, not a shared bucket deadline. The transport also proceeds to secondary requests after a totals 429 instead of stopping new work in that bucket.

   Fix: enforce a shared bucket deadline at dispatch for every entry point, persist it independently from section cadence, honor the latest outstanding deadline, and never let force override it. Test manual refresh, startup/restart, and totals-429 request counts through the production dispatch path.

4. **P1 — Midnight isolation is skipped while rate limited.**

   Location: `LangfuseMenubar/State/AppModel.swift:393–403` and `:855–860`.

   Snapshot rollover happens only inside `refresh`. The midnight handler returns before reaching it when a metrics pause is active; timer and wake handlers also return while paused. A quota deadline extending past midnight leaves yesterday's snapshot under “Today's cost” until the pause expires. The added offline-midnight test does not cover this path because offline refresh still enters `refresh`.

   Fix: reconcile reporting context and invalidate old-day display state before deciding whether network requests are allowed. Test a successful pre-midnight snapshot followed by a 429 lasting into the next day, then midnight/wake without making any request.

5. **P2 — The models compatibility retry no longer handles HTTP 400.**

   Location: `LangfuseMenubar/Services/LangfuseAPIClient.swift:415–430`.

   The cost-only retry runs only when `mPayload.outcome.succeeded` and the response is nil. A server rejecting extra model usage measures with HTTP 400 now produces a failed outcome, so the compatible cost-only query is never issued. Instead the retry is reached for malformed successful responses. That fallback helper also swallows cancellation and 429, leaving the original success outcome in place.

   Fix: trigger fallback on the supported compatibility error, record its actual final outcome, preserve cancellation/pause information, and cache query-shape support. Test 400 → cost-only success, timeout → no fallback, and fallback 429/cancellation.

6. **P2 — Malformed secondary data is marked freshly successful.**

   Location: `LangfuseMenubar/Services/LangfuseAPIClient.swift:559–565`; freshness display at `State/AppModel.swift:1516–1526`.

   Decode failures return `.success` with no value. The scheduler then advances `lastSuccess`, clears failures, and delays the next request by the normal cadence; the footer prefers that schedule timestamp over the snapshot's timestamp. An old chart can appear freshly updated although its replacement never decoded. A level response that decodes but fails `healthSample` validation has the same mismatch.

   Fix: mark a section successful only after producing a valid section value. Preserve its prior data timestamp on malformed payloads and apply a retry policy. Empty successful data remains a distinct valid case. Test malformed JSON and structurally invalid health rows through the transport, merge, and freshness display.

7. **P2 — Failed totals discard successful secondary values but advance their schedules.**

   Location: `LangfuseMenubar/State/AppModel.swift:954–967`.

   All outcomes are applied to schedules first; a failed totals outcome then returns before merging any successful models, health, or chart values. Those sections can be deferred for hours and described as fresh even though their successful values were discarded. The totals failure is also applied twice, once in the loop and once in `applyFetchFailure`, doubling its failure count and accelerating backoff.

   Fix: merge independently successful sections while separately reporting stale/failed totals, and apply every outcome once. Test totals-500 + healthy secondary responses with exact schedule counts and displayed values.

8. **P2 — Refresh interval and budget controls disagree.**

   Location: `LangfuseMenubar/State/AppModel.swift:174–176`, `:83–88`, and `:1114–1119`.

   The timer wakes at `refreshInterval`, while section eligibility uses only the budget preset. With the default 30-minute timer, changing the budget to a five-minute preset still wakes only every 30 minutes. Choosing a one-minute refresh interval with the conservative preset still fetches totals only every 30 minutes. Preset changes do not restart the timer, and the displayed estimate is derived from preset cadence rather than actual dispatch; it additionally combines activity requests with the separately limited Metrics requests.

   Fix: use one scheduling authority and make the controls explicit overrides/presets of it. Schedule the next due operation, and report Metrics and activity request estimates separately. Add timer-driven tests for every interval/preset combination; pure scheduler simulations do not cover this integration.

9. **P2 — Notifications can still post after the user disables them.**

   Location: `LangfuseMenubar/State/AppModel.swift:1252–1270`; coordinator at `Services/NotificationTransitionCoordinator.swift:6–8`.

   After awaiting authorization, validation checks generation and context but not `thresholdNotificationsEnabled`. Disabling notifications does not change either token. A pending authorization can therefore resolve and post after disable/clear. Wrapping an async operation in an actor does not make the entire operation non-reentrant across its awaits. Active edges also advance before delivery; if a newer refresh supersedes a pending post, the next still-breached sample sees no new edge and can lose the notification.

   Fix: revalidate preferences and a transition revision after suspension points, track delivered state separately from observed warnings, and implement an explicit ordered transition queue if serialization is required. Test disable during delayed authorization, supersession while still breached, and clear/post ordering with a suspended notifier.

10. **P2 — The notification-permission notice never receives permission state.**

    Location: `LangfuseMenubar/State/AppModel.swift:81` and `:1198–1203`; `Views/SettingsView.swift:175`.

    `notificationPermissionGranted` is declared but never assigned; the return values of authorization reconciliation are discarded. Settings shows its disabled-permission notice only when this value equals false, so that new recovery path remains hidden.

    Fix: publish the resolved permission result and update it on enabling/activation. Test denied and granted states without restarting.

11. **P2 — New notice actions are hidden from accessibility.**

    Location: `LangfuseMenubar/Views/PopoverView.swift:942–943`.

    `NoticeRow` now contains actionable buttons, but still applies `.accessibilityElement(children: .ignore)` to the entire row with only a text label. The child “Fix credentials”/retry button is not exposed as an accessible action.

    Fix: preserve child controls or provide equivalent explicit accessibility actions. The chart likewise still hides children behind its aggregate label; `.focusable()` plus a tap gesture alone does not establish a complete keyboard activation interaction. Verify both with keyboard and VoiceOver in fixture mode.

**Original work that remains incomplete**

- Totals still wait for secondary operations before the API method returns; the “prompt application” test supplies an already-completed aggregate result and does not measure that delay.
- The model and popover remain large; state/presentation extraction has not been completed.
- Timezone-aware server bucket semantics and legacy latency units still need contract verification.
- Stale authentication errors remain suppressed, icon-only menu-bar status has no freshness cue, and the fixed footer/notice height still needs live visual verification.
- Disconnect suppresses Keychain deletion errors and reports local removal anyway; handle this failure explicitly before presenting successful deletion.

**Validation and recommended next step**

- `xcodegen generate` succeeded with the updated project specification.
- `git diff --check` passed.
- Full Xcode tests were stopped after five minutes without reaching compilation/test output. A separate local transport probe also stalled reading unchanged source dependencies; the review's stalled processes were stopped. No runtime reproduction or passing-test count is claimed. Probe code was kept in `/tmp`, outside the repository.
- Existing section-scheduler tests cover policy in isolation. Existing new model tests largely inject `SectionedFetchResult`, bypassing the production transport branches identified above. Add transport-level subset/cache/fallback tests and model-plus-scheduler integration tests next.
- Fix items 1–4 first, then 5–9; they directly affect whether data updates and whether quota/alert state is trustworthy. UI proposals can proceed in parallel as design inputs. Implement the next visual pass against the corrected data states, with fixture examples for healthy, stale, rate limited, unavailable, and onboarding states.

No application source was changed during this review. The generated Xcode project is ignored; this review document is the only added repository artifact.
