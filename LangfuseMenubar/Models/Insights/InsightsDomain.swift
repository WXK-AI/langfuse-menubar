import Foundation

// MARK: - Identity model

/// The three entities of the Insights data model, kept distinct throughout:
/// harness/tool, provider/model, and account/subscription. One harness can use
/// multiple providers; several harnesses can share one account; one request
/// can be observed by both a harness and an instrumentation source. Never
/// aggregate across these boundaries blindly.

/// A coding harness/tool identity (Codex, Claude Code, Kimi Code, …) — where
/// work happened. A harness is not a provider and not an account.
struct HarnessIdentity: Equatable, Hashable, Sendable, Codable {
    /// Stable reverse-DNS style identifier, e.g. "openai.codex".
    var id: String
    var displayName: String

    static let codex = HarnessIdentity(id: "openai.codex", displayName: "Codex")
    static let claudeCode = HarnessIdentity(id: "anthropic.claude-code", displayName: "Claude Code")
    static let kimiCode = HarnessIdentity(id: "moonshot.kimi-code", displayName: "Kimi Code")
    static let zcode = HarnessIdentity(id: "zai.zcode", displayName: "ZCode")
    static let pi = HarnessIdentity(id: "earendil.pi", displayName: "Pi")
    static let omp = HarnessIdentity(id: "atyrode.omp", displayName: "Oh My Pi")
    static let dsh = HarnessIdentity(id: "deepseek.dsh", displayName: "DeepSeek Harness")
    /// Langfuse is an instrumentation source, not a harness; this identity is
    /// used only to label its observations as supplemental attribution.
    static let langfuse = HarnessIdentity(id: "langfuse.langfuse", displayName: "Langfuse")
}

/// A model provider identity ([OI], Anthropic, Moonshot, Z.ai, DeepSeek) —
/// what performed the inference. Model names live beneath this.
struct ProviderIdentity: Equatable, Hashable, Sendable, Codable {
    /// Stable provider identifier, e.g. "openai".
    var id: String
    var displayName: String

    static let openai = ProviderIdentity(id: "openai", displayName: "OpenAI")
    static let anthropic = ProviderIdentity(id: "anthropic", displayName: "Anthropic")
    static let moonshot = ProviderIdentity(id: "moonshot", displayName: "Moonshot")
    static let zai = ProviderIdentity(id: "zai", displayName: "Z.ai")
    static let deepseek = ProviderIdentity(id: "deepseek", displayName: "DeepSeek")
}

/// An account/subscription identity — the entity owning a quota window,
/// wallet, API bill, or plan. Quota state is scoped to this + the native
/// bucket, never to a harness.
struct AccountIdentity: Equatable, Hashable, Sendable, Codable {
    /// Opaque stable account identifier from the provider.
    var id: String
    var providerId: String
    var displayName: String
    /// Human-visible plan name when the source reports one.
    var planName: String?
}

// MARK: - Usage measures (internal ledger types)

/// Normalized usage measure for the internal ledger — richer than the
/// contract `InsightsMeasure` because it carries provenance: source, harness,
/// provider, account, basis, time scope, and token-category semantics. These
/// never reach the UI directly; the query service folds them into contract
/// measures.
struct UsageMeasure: Equatable, Sendable {
    /// Nonnegative finite value; nil = unavailable (never zero-by-default).
    var value: Double?
    var unit: UsageUnit
    var basis: UsageBasis
    /// What completeness this value claims over its scope.
    var coverage: CoverageState
    var sourceId: String
    var harnessId: String?
    var providerId: String?
    var accountId: String?
    /// Original time scope of the measurement (UTC interval).
    var scopeStart: Date
    var scopeEnd: Date
    /// Reporting timezone the provider's buckets were computed in, when known.
    /// A provider daily bucket with an unknown zone stays source-defined and
    /// is never relabeled as local time.
    var bucketTimeZoneIdentifier: String?
    /// When the source reported this value (freshness).
    var observedAt: Date
}

/// Ledger unit — a superset of contract units for internal bookkeeping.
enum UsageUnit: String, Equatable, Sendable, Codable, CaseIterable {
    case tokens
    case requests
    case turns
    case sessions
    case days
    case percent
    case USD
    case CNY
    case EUR

    var contractUnit: InsightsUnit {
        switch self {
        case .tokens: return .tokens
        case .requests: return .requests
        case .turns: return .turns
        case .sessions: return .sessions
        case .days: return .days
        case .percent: return .percent
        case .USD: return .USD
        case .CNY: return .CNY
        case .EUR: return .EUR
        }
    }
}

/// Ledger basis. Money bases stay distinct through aggregation: observed API
/// cost, provider-billed amounts, and API-equivalent estimates are never mixed
/// or summed, and none of them is subscription allowance.
enum UsageBasis: String, Equatable, Sendable, Codable, CaseIterable {
    case reported
    case observed
    case estimated
    case observedApiCost
    case providerBilled
    case apiEquivalentEstimate

    var contractBasis: InsightsBasis {
        switch self {
        case .reported: return .reported
        case .observed: return .observed
        case .estimated: return .estimated
        case .observedApiCost: return .observedApiCost
        case .providerBilled: return .providerBilled
        case .apiEquivalentEstimate: return .apiEquivalentEstimate
        }
    }
}

/// Completeness of a ledger value over its scope.
enum CoverageState: String, Equatable, Sendable, Codable, CaseIterable {
    case complete
    case partial
    /// Unavailable requires a nil value.
    case unavailable

    var contractCoverage: InsightsCoverage {
        switch self {
        case .complete: return .complete
        case .partial: return .partial
        case .unavailable: return .unavailable
        }
    }
}

/// Exclusive token-category semantics. Providers differ on whether cached
/// input is already included in input and whether reasoning output is already
/// included in output; totals preserve the reported convention rather than
/// adding subsets into totals that already contain them.
enum TokenCategorySemantics: String, Equatable, Sendable, Codable {
    /// input already includes cacheRead; output already includes reasoning.
    case inclusive
    /// cacheRead/reasoning are separate from input/output and may be added.
    case exclusive
    /// Unknown convention — do not add anything into the totals.
    case unknown
}

/// One provider daily aggregate bucket as stored in the ledger: an upsertable
/// (not appendable) row keyed by source/account/day with its original bounds
/// and timezone preserved.
struct ProviderDayBucket: Equatable, Sendable {
    var sourceId: String
    var accountId: String?
    var day: String
    /// Original bucket bounds (UTC); a relabeled local day is forbidden.
    var bucketStart: Date
    var bucketEnd: Date
    var bucketTimeZone: String?
    var metrics: [UsageMetricKey: UsageMeasure]
    /// Monotonic revision for upserts; a revised bucket replaces, never adds.
    var revision: Int
}

/// Stable keys for the metric dimensions a bucket can carry.
enum UsageMetricKey: String, Equatable, Sendable, Codable, CaseIterable {
    case inputTokens
    case outputTokens
    case totalTokens
    case cacheReadTokens
    case reasoningTokens
    case requests
    case turns
    case sessions
    case activeDays
    case apiCost
}

/// Stored quota window state, scoped to provider account + native bucket
/// identity (not per-harness). Sparse updates merge field-wise.
struct QuotaAccountState: Equatable, Sendable {
    var account: AccountIdentity
    /// Provider/account/native limit-group identity.
    var bucketScopeId: String
    /// Connector instance that last observed this account.
    var observingSourceId: String
    var state: QuotaState
    var origin: QuotaObservationOrigin
    var observedAt: Date?
    var staleAfter: Date?
    var windows: [QuotaWindowState]
}

/// One quota window's stored state. `usedPercent` above 100 is preserved in
/// storage; only the UI clamps the drawn bar.
struct QuotaWindowState: Equatable, Sendable {
    /// Stable native window/limit identifier.
    var id: String
    var label: String
    var durationMinutes: Int?
    /// Provider-reported percentage, or one computed from valid same-window
    /// native used/limit values. Nil when neither is available.
    var usedPercent: Double?
    /// Native used value when reported (own unit semantics).
    var usedNative: Double?
    /// Native limit value when reported (nil/0 = unknown).
    var limitNative: Double?
    var resetAt: Date?
    /// Per-field observation timestamps, surviving reloads. Sparse updates
    /// touch only the fields they actually carried.
    var lastObservedFieldAt: [String: Date]
}

/// Tri-state patch value for sparse quota updates: absent fields preserve the
/// stored value, explicit `.clear` erases it (the source asserted it is now
/// unknown), `.set` replaces it.
enum Patched<Value> {
    /// The observation said nothing about this field: keep the stored value.
    case absent
    /// The observation explicitly reported the field as absent/unknown.
    case clear
    /// The observation carried a new value.
    case set(Value)

    var isAbsent: Bool {
        if case .absent = self { return true }
        return false
    }
}

/// One window's contribution to a quota patch. Fields are tri-state; `id`
/// identifies the native window the patch targets.
struct QuotaWindowPatch {
    var id: String
    /// Window label; nil preserves the stored label (labels are required and
    /// never cleared).
    var label: String?
    var durationMinutes: Patched<Int>
    var usedPercent: Patched<Double>
    var usedNative: Patched<Double>
    var limitNative: Patched<Double>
    var resetAt: Patched<Date>
    /// When each carried field was observed (written into the window's
    /// per-field timestamp record).
    var observedAt: Date
}

/// A sparse quota-account observation. Account-level fields that are nil
/// preserve stored values; windows merge field-wise per `QuotaWindowPatch`.
struct QuotaAccountPatch {
    var account: AccountIdentity
    var bucketScopeId: String
    var observingSourceId: String
    var state: QuotaState
    var origin: QuotaObservationOrigin
    var observedAt: Date?
    var staleAfter: Date?
    var windows: [QuotaWindowPatch]
}

/// A connector's connection and capability state as the registry tracks it.
struct SourceRegistration: Equatable, Sendable {
    var sourceId: String
    var displayName: String
    var harness: HarnessIdentity?
    var provider: ProviderIdentity?
    var account: AccountIdentity?
    var connectionState: ConnectionState
    var capabilities: Set<SourceCapability>
    var overlapPolicy: OverlapPolicy
    /// First day collection covers, or nil (never fabricated).
    var collectionStartDay: String?
    var lastSuccessAt: Date?
    var coverageNote: String?
}
