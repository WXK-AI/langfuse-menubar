import Foundation

/// Last successful usage snapshot shown in the menu bar / popover.
struct UsageSnapshot: Equatable, Sendable {
    var metrics: DailyMetrics
    /// Alias for primary (totals) last refresh — used by UI "Last refresh".
    var refreshedAt: Date
    var hostString: String
    /// Identity of the connection/day/credential revision these values belong to.
    /// A merge with an incompatible context replaces (never mixes) the data.
    var context: QueryContext?

    init(
        metrics: DailyMetrics = .empty,
        refreshedAt: Date = Date(),
        hostString: String = "",
        context: QueryContext? = nil
    ) {
        var m = metrics
        m.totalsRefreshedAt = refreshedAt
        m.clearFetchMetadata()
        self.metrics = m
        self.refreshedAt = refreshedAt
        self.hostString = hostString
        self.context = context
    }

    /// Convenience: today's total cost from the metrics pack.
    var todayCost: Double? { metrics.totalCost }

    /// Totals last refresh (primary).
    var totalsRefreshedAt: Date {
        get { metrics.totalsRefreshedAt }
        set {
            metrics.totalsRefreshedAt = newValue
            refreshedAt = newValue
        }
    }

    /// Breakdown last refresh (min of per-section); nil if never fetched successfully.
    var breakdownRefreshedAt: Date? {
        get { metrics.breakdownRefreshedAt }
        set { metrics.breakdownRefreshedAt = newValue }
    }

    var modelsRefreshedAt: Date? {
        get { metrics.modelsRefreshedAt }
        set { metrics.modelsRefreshedAt = newValue }
    }

    var levelsRefreshedAt: Date? {
        get { metrics.levelsRefreshedAt }
        set { metrics.levelsRefreshedAt = newValue }
    }

    /// Latest observation activity timestamp (privacy-safe: time only).
    var lastActivityAt: Date? {
        get { metrics.lastActivityAt }
        set { metrics.lastActivityAt = newValue }
    }

    /// When last-activity was last successfully fetched.
    var lastActivityRefreshedAt: Date? {
        get { metrics.lastActivityRefreshedAt }
        set { metrics.lastActivityRefreshedAt = newValue }
    }

    var compatibilityDegraded: Bool {
        get { metrics.compatibilityDegraded }
        set { metrics.compatibilityDegraded = newValue }
    }

    /// True when no core-only activity path exists on this server; the activity
    /// row shows "unavailable" instead of silently using the legacy endpoint.
    var activityUnavailable: Bool {
        get { metrics.activityUnavailable }
        set { metrics.activityUnavailable = newValue }
    }

    static let empty = UsageSnapshot(
        metrics: .empty,
        refreshedAt: .distantPast,
        hostString: ""
    )

    /// Apply a fetch result: always update totals; merge breakdown per secondary success flags.
    mutating func mergeFetchResult(
        _ incoming: DailyMetrics,
        includeBreakdown: Bool,
        hostString: String,
        at date: Date = Date()
    ) {
        metrics = DailyMetricsAssembler.merge(
            previous: metrics,
            fetched: incoming,
            includeBreakdown: includeBreakdown,
            at: date
        )
        refreshedAt = date
        self.hostString = hostString
    }

    /// Apply a typed per-section fetch result under context rules:
    /// an incompatible context (different connection, credentials, timezone, or
    /// reporting day) replaces the whole snapshot instead of merging, so values
    /// from another project/day can never appear as current.
    mutating func applyFetchResult(
        _ result: SectionedFetchResult,
        hostString: String,
        context: QueryContext,
        at date: Date = Date()
    ) {
        if let existing = self.context, !existing.isCompatible(with: context) {
            self = .empty
        }
        self.context = context
        self.hostString = hostString

        if let totals = result.totals {
            metrics.totalCost = totals.totalCost
            metrics.totalTokens = totals.totalTokens
            metrics.observationCount = totals.observationCount
            metrics.avgLatencyMs = totals.avgLatencyMs
            metrics.p95LatencyMs = totals.p95LatencyMs
            metrics.totalsRefreshedAt = date
            metrics.compatibilityDegraded = result.compatibilityDegraded
            refreshedAt = date
        }
        if let models = result.topModels {
            metrics.topModels = models
            metrics.modelsRefreshedAt = date
        }
        if let health = result.health {
            metrics.health = health
            metrics.errorCount = health.errorCount
            metrics.levelsRefreshedAt = date
        }
        if let sparkline = result.sparkline {
            metrics.sparkline = sparkline
            metrics.sparklineRefreshedAt = date
        }
    }
}
