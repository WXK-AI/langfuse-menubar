import Foundation

/// Aggregated usage metrics for the local calendar day.
struct DailyMetrics: Equatable, Sendable {
    var totalCost: Double?
    var totalTokens: Double?
    var observationCount: Double?
    var avgLatencyMs: Double?
    var p95LatencyMs: Double?
    var errorCount: Double?
    var topModels: [ModelCost]
    /// Seven local-calendar daily cost points, oldest first when available.
    var sparkline: [DailyCostPoint]
    /// When totals fields were last successfully refreshed.
    var totalsRefreshedAt: Date
    /// When top-models breakdown was last successfully refreshed.
    var modelsRefreshedAt: Date?
    /// When error-level breakdown was last successfully refreshed.
    var levelsRefreshedAt: Date?
    /// When the daily-cost sparkline query was last successfully decoded.
    var sparklineRefreshedAt: Date?
    /// Most recent observation `startTime` from Observations API v2 (core fields only).
    var lastActivityAt: Date?
    /// When last-activity was last successfully refreshed (even if value unchanged / empty).
    var lastActivityRefreshedAt: Date?
    /// True when the server has no core-only activity endpoint and no compatible
    /// path exists. Activity stays hidden in that state — the app never falls
    /// back to the content-bearing legacy observations endpoint (privacy rule).
    var activityUnavailable: Bool
    /// Errors + total observations sampled by the same count-by-level query.
    /// Replaced only as a pair, so totals refreshes can never re-derive the
    /// error rate against a newer denominator.
    var health: HealthSample?
    /// True when totals came from the cost-only HTTP 400 fallback (limited server support).
    var compatibilityDegraded: Bool

    /// Transient fetch metadata: models secondary query decoded (nil = not attempted).
    /// Not meaningful in stored snapshots after merge.
    var modelsQuerySucceeded: Bool?
    /// Transient fetch metadata: levels secondary query decoded (nil = not attempted).
    var levelsQuerySucceeded: Bool?
    /// Transient fetch metadata: sparkline secondary query decoded (nil = not attempted).
    var sparklineQuerySucceeded: Bool?

    /// When breakdown fields were last successfully refreshed (min of per-section stamps).
    /// Used as the single cadence gate for the breakdown pack.
    var breakdownRefreshedAt: Date? {
        get {
            [modelsRefreshedAt, levelsRefreshedAt, sparklineRefreshedAt]
                .compactMap { $0 }
                .min()
        }
        set {
            // Assigning the combined stamp updates all breakdown sections (legacy / tests).
            modelsRefreshedAt = newValue
            levelsRefreshedAt = newValue
            sparklineRefreshedAt = newValue
        }
    }

    init(
        totalCost: Double? = nil,
        totalTokens: Double? = nil,
        observationCount: Double? = nil,
        avgLatencyMs: Double? = nil,
        p95LatencyMs: Double? = nil,
        errorCount: Double? = nil,
        topModels: [ModelCost] = [],
        sparkline: [DailyCostPoint] = [],
        totalsRefreshedAt: Date = Date(),
        modelsRefreshedAt: Date? = nil,
        levelsRefreshedAt: Date? = nil,
        sparklineRefreshedAt: Date? = nil,
        breakdownRefreshedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        lastActivityRefreshedAt: Date? = nil,
        activityUnavailable: Bool = false,
        health: HealthSample? = nil,
        compatibilityDegraded: Bool = false,
        modelsQuerySucceeded: Bool? = nil,
        levelsQuerySucceeded: Bool? = nil,
        sparklineQuerySucceeded: Bool? = nil
    ) {
        self.totalCost = totalCost
        self.totalTokens = totalTokens
        self.observationCount = observationCount
        self.avgLatencyMs = avgLatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.errorCount = errorCount
        self.topModels = topModels
        self.sparkline = sparkline
        self.totalsRefreshedAt = totalsRefreshedAt
        // Prefer explicit per-section stamps; fall back to combined breakdownRefreshedAt.
        if modelsRefreshedAt != nil || levelsRefreshedAt != nil || sparklineRefreshedAt != nil {
            self.modelsRefreshedAt = modelsRefreshedAt
            self.levelsRefreshedAt = levelsRefreshedAt
            self.sparklineRefreshedAt = sparklineRefreshedAt
        } else {
            self.modelsRefreshedAt = breakdownRefreshedAt
            self.levelsRefreshedAt = breakdownRefreshedAt
            self.sparklineRefreshedAt = breakdownRefreshedAt
        }
        self.lastActivityAt = lastActivityAt
        self.lastActivityRefreshedAt = lastActivityRefreshedAt
        self.activityUnavailable = activityUnavailable
        self.health = health
        self.compatibilityDegraded = compatibilityDegraded
        self.modelsQuerySucceeded = modelsQuerySucceeded
        self.levelsQuerySucceeded = levelsQuerySucceeded
        self.sparklineQuerySucceeded = sparklineQuerySucceeded
    }

    static let empty = DailyMetrics(totalsRefreshedAt: .distantPast)

    /// Drop transient fetch flags after merging into a stored snapshot.
    mutating func clearFetchMetadata() {
        modelsQuerySucceeded = nil
        levelsQuerySucceeded = nil
        sparklineQuerySucceeded = nil
    }

    /// Error fraction in `0...1` from the paired health sample (errors and
    /// observations fetched by the same query at the same time). Totals-only
    /// refreshes therefore cannot move the rate, and a rate above 100% across
    /// midnight is impossible by construction.
    var errorRate: Double? {
        health?.errorRate
    }
}

/// One entry in the top-models-by-cost list.
struct ModelCost: Equatable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let cost: Double
    /// Per-model usage from the enriched models query; nil on servers that
    /// only answer the legacy cost-only query.
    var inputTokens: Double? = nil
    var outputTokens: Double? = nil
    var totalTokens: Double? = nil
    var observationCount: Double? = nil
    /// Prompt-cache reads / creations where the source reports them.
    var cacheReadTokens: Double? = nil
    var cacheCreationTokens: Double? = nil
    /// True only when the backend guarantees the token-category semantics that
    /// make a derived cache-hit rate meaningful (input, cache-read, and
    /// cache-creation are mutually exclusive categories of the same prompt).
    /// Without that guarantee the categories can overlap or use different
    /// bases, so the UI must not derive a rate.
    var hasCacheTokenSemantics: Bool = false

    /// Cache-hit share (reads over total input-side tokens). Derived only when
    /// the backend asserts the token-category semantics; otherwise nil so the
    /// UI shows "not reported" rather than a misleading number.
    var cacheHitRate: Double? {
        guard hasCacheTokenSemantics, let cacheReadTokens else { return nil }
        let base = (inputTokens ?? 0) + cacheReadTokens + (cacheCreationTokens ?? 0)
        guard base > 0 else { return nil }
        return cacheReadTokens / base
    }
}

/// One daily total-cost point in the seven-day popover history.
struct DailyCostPoint: Equatable, Sendable, Identifiable {
    let day: Date
    let cost: Double?

    var id: Date { day }
}
