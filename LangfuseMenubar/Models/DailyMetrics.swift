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
    /// When totals fields were last successfully refreshed.
    var totalsRefreshedAt: Date
    /// When breakdown fields (topModels + errorCount) were last successfully refreshed.
    var breakdownRefreshedAt: Date?
    /// Most recent observation `startTime` from Observations API v2 (core fields only).
    var lastActivityAt: Date?
    /// When last-activity was last successfully refreshed (even if value unchanged).
    var lastActivityRefreshedAt: Date?

    /// Transient fetch metadata: models secondary query decoded (nil = not attempted).
    /// Not meaningful in stored snapshots after merge.
    var modelsQuerySucceeded: Bool?
    /// Transient fetch metadata: levels secondary query decoded (nil = not attempted).
    var levelsQuerySucceeded: Bool?

    init(
        totalCost: Double? = nil,
        totalTokens: Double? = nil,
        observationCount: Double? = nil,
        avgLatencyMs: Double? = nil,
        p95LatencyMs: Double? = nil,
        errorCount: Double? = nil,
        topModels: [ModelCost] = [],
        totalsRefreshedAt: Date = Date(),
        breakdownRefreshedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        lastActivityRefreshedAt: Date? = nil,
        modelsQuerySucceeded: Bool? = nil,
        levelsQuerySucceeded: Bool? = nil
    ) {
        self.totalCost = totalCost
        self.totalTokens = totalTokens
        self.observationCount = observationCount
        self.avgLatencyMs = avgLatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.errorCount = errorCount
        self.topModels = topModels
        self.totalsRefreshedAt = totalsRefreshedAt
        self.breakdownRefreshedAt = breakdownRefreshedAt
        self.lastActivityAt = lastActivityAt
        self.lastActivityRefreshedAt = lastActivityRefreshedAt
        self.modelsQuerySucceeded = modelsQuerySucceeded
        self.levelsQuerySucceeded = levelsQuerySucceeded
    }

    static let empty = DailyMetrics(totalsRefreshedAt: .distantPast, breakdownRefreshedAt: nil)

    /// Drop transient fetch flags after merging into a stored snapshot.
    mutating func clearFetchMetadata() {
        modelsQuerySucceeded = nil
        levelsQuerySucceeded = nil
    }

    /// Error fraction in `0...1` when both error and observation counts are known and observations > 0.
    /// `nil` when errorCount is unavailable (level query missing), observationCount is nil/0, or division would be undefined.
    var errorRate: Double? {
        guard let errorCount else { return nil }
        guard let observationCount, observationCount > 0 else { return nil }
        return errorCount / observationCount
    }
}

/// One entry in the top-models-by-cost list.
struct ModelCost: Equatable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let cost: Double
}

/// Top models + error count from secondary Metrics queries.
struct BreakdownMetrics: Equatable, Sendable {
    var topModels: [ModelCost]
    var errorCount: Double?
    var refreshedAt: Date

    init(
        topModels: [ModelCost] = [],
        errorCount: Double? = nil,
        refreshedAt: Date = Date()
    ) {
        self.topModels = topModels
        self.errorCount = errorCount
        self.refreshedAt = refreshedAt
    }

    static let empty = BreakdownMetrics(refreshedAt: .distantPast)
}
