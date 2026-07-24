import Foundation

/// Last successful usage snapshot shown in the menu bar / popover.
struct UsageSnapshot: Equatable, Sendable {
    var metrics: DailyMetrics
    /// Alias for primary (totals) last refresh — used by UI "Last refresh".
    var refreshedAt: Date
    var hostString: String

    init(
        metrics: DailyMetrics = .empty,
        refreshedAt: Date = Date(),
        hostString: String = ""
    ) {
        var m = metrics
        m.totalsRefreshedAt = refreshedAt
        m.clearFetchMetadata()
        self.metrics = m
        self.refreshedAt = refreshedAt
        self.hostString = hostString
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
}
