# Usage Insights — implementation handoff

Prepared September 10, 2026. User-selected implementation split: **Kimi K3 owns UI/UX; GLM 5.3 owns backend/integrations.** This package defines the feature and their shared boundary. It does not launch either model or implement the application.

**Product direction**

Extend the native macOS menu-bar utility with a larger **Insights** window. Use the supplied screenshot's information hierarchy: overview cards, a prominent contribution heatmap, usage trends, and detailed breakdowns. Preserve the fast menu-bar surface. The screenshot's video controls, Chinese social-app navigation, pink cast, and background wallpaper are not application requirements.

The feature covers three different entities:

| Entity | Examples | What it explains |
| --- | --- | --- |
| Harness/tool | Claude Code, Codex, Kimi Code, ZCode, Pi, Oh My Pi, DeepSeek Harness | Where work happened |
| Model/provider | Anthropic, OpenAI, Moonshot, Z.ai, DeepSeek; individual models underneath | What performed the inference |
| Account/plan | A ChatGPT subscription, Claude subscription, Kimi plan, Z.ai Coding Plan, API account | Who owns the quota or bill |

Langfuse is an instrumentation/analytics source and may observe work already recorded by a harness. A model name such as Kimi K3 or GLM 5.3 is not itself a harness. Preserve these distinctions in filters, storage, and totals.

**Read in this order**

1. `DATA_CONTRACT.md` and `insights-v1.schema.json` — the shared contract.
2. `PLATFORM_SUPPORT.md` — researched integration capabilities and limitations.
3. `KIMI_UI_BRIEF.md` — UI scope, interaction requirements, and prompt.
4. `GLM_BACKEND_BRIEF.md` — architecture, dependencies, tests, and prompt.

The `fixtures/` directory provides fictional complete, partial, and disconnected dashboard payloads. Every fixture is explicitly marked `mode: demo`; do not silently substitute it for live data.

**Delivery order**

| Stage | Kimi K3 | GLM 5.3 | Integration gate |
| --- | --- | --- | --- |
| A | Build the native window against fixtures | Resolve the regressions in `../FIX_REVIEW_2026-09-09.md`; define Swift DTOs matching this contract | Both accept the same versioned payloads |
| B | Heatmap selection, filters, quota cards, empty/stale/partial states | Local store, deduplication, source capability registry, existing Langfuse adapter | Accurate single-source dashboard |
| C | Connection-specific guidance and account switcher | Codex adapter; Claude status-line/telemetry bridge; experimental Kimi quota adapter | Real values with source and freshness |
| D | Tool/provider breakdown and source coverage details | Pi/OMP opt-in history; OMP broker integration; DSH explicit-root adapter | No cross-source double counting |
| E | Polishing and visual QA | ZCode export/API integration when a usable external interface is established; remaining performance work | No unsupported connector advertised as connected |

Kimi can begin stage A immediately while GLM addresses the backend prerequisites. Integration comes after those tests, rather than depending on mock successes as proof of transport correctness.

**Definition of success**

- A user can answer “When did I use these tools?”, “Which projects/models drove usage?”, and “Which account is closest to a limit?” from one window.
- Every number has a known unit, time scope, source, completeness, and freshness. Unknown never means zero.
- Subscription percentages belong to individual account/bucket windows. No universal combined “subscription remaining” percentage is created.
- API-equivalent estimates, reported API cost, and subscription invoices remain distinct. Tokens measure activity, not productivity, and are not interchangeable units of work across models.
- No provider account, harness setting, credential, or subscription is changed just by opening the dashboard.

Keep the current app/bundle identity during this work. A broader product rename can be a separate decision so existing Keychain access and installation identity remain stable.
