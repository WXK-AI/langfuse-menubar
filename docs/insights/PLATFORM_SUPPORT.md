# Researched platform support

Checked September 10, 2026. These are integration findings and implementation recommendations, not claims that connectors already exist in this app. Feature-detect installed versions and document tested ones. “Not established” means the research did not establish a supported interface; it is not proof that none can ever exist.

| Source/tool | Identity | Usage/heatmap route | Subscription limits | Readiness |
| --- | --- | --- | --- | --- |
| Langfuse | Analytics/instrumentation source | Existing aggregate Metrics API; extend bounded history carefully | Its API quota is different from the model subscription being observed | Existing integration; fix review first |
| Codex | OpenAI coding harness | App Server `account/usage/read` supplies optional account daily token buckets; detail attribution is a separate capability | `account/rateLimits/read` plus updates; preserve multiple native bucket IDs | First automatic account adapter |
| Claude Code | Anthropic coding harness | Opt-in status-line/runtime metrics and OpenTelemetry; historical coverage begins when collected unless a separate import is enabled | Documented status-line `rate_limits` for supported subscription sessions | Supported bridge/telemetry adapter |
| Kimi Code | Moonshot/Kimi CLI and product | Optional explicit local usage import or future metrics-only export; no assumed aggregate history route | Authenticated local Kimi Web `GET /api/v1/oauth/usage` | Experimental quota adapter with version checks |
| Pi | `@earendil-works/pi-coding-agent` | Explicit local session import or metrics-only extension/export | Determined by the underlying connected provider/account, not Pi itself | Opt-in history adapter after schema tests |
| Oh My Pi / OMP | `@oh-my-pi/pi-coding-agent` | Local session import/export; optional broker history | Configured OMP auth broker documents usage endpoints; capability varies by provider | Optional broker/local adapter |
| DeepSeek Harness / DSH | Official `@deepseek-ai/dsh` | Explicit configured persistence root or metrics-only plugin; storage can be compressed | No universal plan-limit interface established by this review | Later adapter; validate configuration/schema |
| ZCode | Z.ai desktop coding harness | Official UI shows app usage; external export/schema not established | Official UI shows Coding Plan quota; external automation interface not established | Show planned/unavailable until verified integration |

**Codex**

Use the official App Server handshake and version-compatible schemas. Daily account usage can be null and requires Codex-service-backed authentication; API-key-only and Bedrock modes do not provide that account history endpoint. Quota snapshots have independent windows and optional fields. Do not call inference, reset-consumption, or email endpoints. Let the official runtime own login credentials through an explicitly chosen connection flow. [Official App Server documentation](https://learn.chatgpt.com/docs/app-server).

**Claude Code**

The status-line interface documents `rate_limits.five_hour` and `rate_limits.seven_day`, with `used_percentage` and `resets_at`. Each can be absent; data appears only in supported account/session conditions after an API response. Treat this as last-observed subscription data and feature-detect fields instead of assuming a CLI version guarantees them. Preserve an existing status-line configuration when adding a bridge. [Official status-line contract](https://code.claude.com/docs/en/statusline).

OpenTelemetry provides usage metrics/events for forward collection. Cost figures are approximations, not authoritative bills. Default bridge/export allowlists must exclude content and sensitive tool payloads, even if the user's broader telemetry configuration enables them. [Official monitoring documentation](https://code.claude.com/docs/en/monitoring-usage).

**Kimi Code**

The local server API is explicitly experimental; authenticated live OpenAPI/AsyncAPI specifications take precedence over the prose docs. Connect to an explicitly configured loopback instance with normal bearer authentication. Check both transport status and the JSON envelope's `code`, then the usage result's `kind`. Usage has nullable summary, limit rows with `used`, `limit`, optional windows/reset, and a separate extra-usage wallet. Normalize the exact installed schema; compute percentage only with valid finite values and a positive limit. Do not equate wallet balance with plan remaining. [Official Server API](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/server-api.html).

Kimi's membership quota is shared across relevant tools/devices/API keys; show one account quota, not a fresh allowance per harness. [Official membership guide](https://www.kimi.com/code/docs/en/kimi-code/membership.html).

Session snapshot/transcript APIs are not harmless analytics endpoints: they can contain messages and other state. A WebSocket subscription can also deliver content even if the receiver later ignores it. Do not use either as a metrics-only feed without verifying server-side filtering. For v1, quota is the established API integration; historical token usage requires a separately reviewed opt-in importer or sanitized export. Local session layouts are versioned implementation inputs, not a stable public account-usage API. [Official session guide](https://www.kimi.com/code/docs/en/kimi-code-cli/guides/sessions.html).

**Pi and OMP**

Pi is the coding agent documented at [pi.dev](https://pi.dev/) and the [Earendil upstream repository](https://github.com/earendil-works/pi). Session records can support a contribution map, but selected roots, versioned parsing, cumulative-vs-delta handling, and branch/reimport deduplication are required. A fork changing storage shape should produce an adapter-version mismatch, not fabricated data.

OMP is [Oh My Pi's upstream project](https://github.com/atyrode/omp). Its [auth-broker guide](https://github.com/atyrode/omp/blob/main/docs/auth-broker-gateway.md) documents authenticated `/v1/usage` and `/v1/usage/history`. This is an optional configured broker, not an endpoint guaranteed on every OMP installation. Connect only when the user supplies an appropriate endpoint/access method; respect broker caching and the underlying account scope. Never discover access tokens by scanning agent configuration files.

**DSH**

DeepSeek's official page explicitly installs `@deepseek-ai/dsh`. Its plugin architecture means a local session-persistence root is deployment/configuration dependent. Do not hardcode a universal home directory or enable optional telemetry merely to obtain usage. Use an explicitly selected persistence/export source, validate the configured schema/compression, and derive only supported measures. [Official Harness page](https://www.deepseek.com/harness/en/), [upstream JSONL persistence package](https://github.com/deepseek-ai/deepseek-harness/tree/master/packages/session/session-persistence-jsonl).

**ZCode**

ZCode is Z.ai's desktop harness. Official documentation distinguishes local “App Usage” from “Coding Plan” quotas. This establishes product capability, not permission or a documented interface for another app to extract it. Provide an honest unavailable/planned connector and an official destination link until a supported export or external API is verified. Do not reverse-engineer private credential storage, scrape the UI, or invent an endpoint. [Official usage documentation](https://zcode.z.ai/en/docs/usage-stats).

**“Real time” means source-dependent freshness**

Use notifications/exports where supported and bounded polling otherwise. Show “Updated N seconds ago,” “Observed in session,” or “Stale,” along with the source. Background account activity, provider reporting lag, shared accounts, and unsupported endpoints mean the app cannot promise continuously exact live quota on every platform. Never fill an unavailable quota with a token-derived estimate.
