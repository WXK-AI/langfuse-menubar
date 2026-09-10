# Kimi K3 — native UI/UX brief

**Goal:** create a professional macOS Insights window inspired by the user's screenshot. Work in SwiftUI within this repository; retain the existing menu-bar utility. Backend collection belongs to GLM 5.3. Build against the shared contract and fictional fixtures until its provider is available.

**Visual direction**

- Use restrained native materials, a graphite/neutral base, semantic text colors, subtle dividers, and one consistent heatmap accent. Support light and dark mode equally.
- Treat the screenshot as layout inspiration. Avoid reproducing the red wallpaper tint or social/video chrome.
- Start around 1120 × 780 points, with a usable layout at 900 × 640. Confirm these sizes through rendering; avoid fixed vertical layouts that push actions off screen.
- Use a clear type hierarchy, tabular numerals, readable 11–13 point metadata, and generous grouping. Large token counts may be abbreviated, with exact values in a tooltip or detail view.
- Name the feature “Insights” or “Usage Insights”; do not rename the app or change its bundle identifier.

**Layout and information hierarchy**

1. A compact sidebar: Overview, Usage, Accounts & Limits, Connections. Projects/models can be detail views rather than empty top-level destinations.
2. Header: title, reporting period, source filter, last update, Refresh. Filters distinguish tool/harness from provider/account.
3. Four overview cards: today’s tokens, selected-period tokens, observed active days, and reported/estimated API cost with the basis visible. Substitute an honest unavailable state if a source lacks a measure. Do not use “All time” for data collected only since installation.
4. The contribution heatmap is the main visual: six months by default, with 3/6/12-month options. Metric switch supports tokens, requests, or completed turns only when the selected sources provide that metric.
5. A trend panel beside/below the heatmap: daily usage and source breakdown, with the same period and measure as the selected view.
6. Account-limit cards: one per account/bucket group, with independent windows, remaining/used labels, reset time, source freshness, and connection state.
7. Detail tables: top tools, models, and projects for the selected period/day. Show unavailable/partial attribution rather than inventing allocations.

**Heatmap behavior**

- Seven rows, month/day labels, clear legend, keyboard focus, full-date accessible labels, and click/keyboard day selection.
- Distinguish a measured zero from no history and partial coverage. Unknown cells must not count as inactive days. A future cell is disabled, not zero.
- Hover/select reveals exact value, unit, date, contributors, and coverage. Selecting a day updates the detail panel; a clear action restores the period view.
- A metric/period/source change must update cards, legend, trend, and breakdown consistently. Backend provides the already-aggregated values.
- If source-day timezone cannot be reconciled with the selected reporting calendar, label it “Source day” and keep it a separate series. Never move a server aggregate into a local date by merely changing its label.
- The intensity scale remains stable during a comparison and is explained by the legend. Do not use the same intensity for unrelated units.

**Limit-card behavior**

- Show each provider-returned window, not a hardcoded universal daily/weekly pair. Example: 5-hour window and 7-day window for one account, a separate wallet balance where supported.
- Account quota can be shared by several tools: display that relationship once, and do not repeat/add it per harness.
- Render authoritative used percentage and derived remaining percentage only when available. Show a deadline/countdown when reported; elapsed countdown does not prove quota replenished until a fresh snapshot arrives.
- Always distinguish “Updated just now,” “Last observed during a session,” “Stale,” “Manual,” “Unsupported,” and “Sign in required.” Use the data contract’s state/provenance.
- A rate-limited source shows its next allowed refresh; Refresh must honor backend eligibility.
- Kimi’s local API is experimental: an unsupported version should leave a useful history view and connection guidance, not an empty window or fake 0% card.

**Interaction and accessibility**

- Add “Open Insights” to the popover and a discoverable keyboard shortcut. Opening/closing Insights participates in the app’s Dock activation policy alongside Settings; closing one window must not hide the Dock while another is open.
- Preserve native window resizing, keyboard navigation, selection, contextual help, and platform conventions.
- Do not hide child buttons with `accessibilityElement(children: .ignore)`. Day cells should be actual accessible controls with an activation action.
- Keep common actions reachable with many notices, long model names, missing data, and small windows. Use concise recovery notices rather than a wall of banners.
- Expose the provenance/completeness explanation in a small detail surface; keep transport implementation terminology out of the primary flow.

**Ownership boundary**

Kimi owns `Views/Insights/*`, presentation formatting/components, navigation, previews, and UI tests. Consume `InsightsSnapshot` through a mockable data provider; do not read credentials/session folders, call external APIs, calculate quota consumption from token counts, implement deduplication, or mutate GLM’s collectors. Treat contract changes as coordinated edits to the schema, fixtures, and both implementations.

**Review artifacts required**

- Screenshots at default and minimum window size in light/dark mode.
- Complete/demo, partial history, rate-limited, auth-required, disconnected, and unknown-quota states.
- A short recording or repeatable steps showing source filtering, metric switching, day selection, keyboard navigation, and opening/closing windows.
- Identify which data-provider methods are still mocked. No “live” marketing label on fictional data.

**Prompt to give Kimi K3**

> Implement the native SwiftUI Usage Insights window described in this brief. First read DATA_CONTRACT.md, insights-v1.schema.json, PLATFORM_SUPPORT.md, and the fixtures in this directory. Use the user’s supplied dashboard screenshot for information hierarchy and the brief for macOS interaction/visual direction. Preserve the existing application identity and user changes. Own UI/UX and presentation only; GLM 5.3 owns collection, storage, account quotas, and aggregation. Build against a mockable provider using explicitly labeled demo fixtures, with complete/partial/disconnected states. Do not invent supported APIs, real account values, historical data, or a universal quota percentage. Deliver working native navigation, accessible heatmap interactions, quota cards, filters, breakdowns, and rendered light/dark QA evidence. Make the minimum coordinated edit needed to expose Open Insights; document shared-file edits for GLM.
