import Foundation

/// Last successful usage snapshot shown in the menu bar / popover.
struct UsageSnapshot: Equatable, Sendable {
    var metrics: DailyMetrics
    var refreshedAt: Date
    var hostString: String

    init(
        metrics: DailyMetrics = .empty,
        refreshedAt: Date = Date(),
        hostString: String = ""
    ) {
        self.metrics = metrics
        self.refreshedAt = refreshedAt
        self.hostString = hostString
    }

    /// Convenience: today's total cost from the metrics pack.
    var todayCost: Double? { metrics.totalCost }

    static let empty = UsageSnapshot(
        metrics: .empty,
        refreshedAt: .distantPast,
        hostString: ""
    )
}
