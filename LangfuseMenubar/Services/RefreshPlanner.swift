import Foundation

/// Pure helpers deciding when breakdown (top models + errors) should be fetched.
enum RefreshPlanner {
    /// Minimum interval between automatic breakdown refreshes (1 hour).
    static let breakdownMinimumInterval: TimeInterval = 3600

    /// Whether the next refresh should include the breakdown pack.
    /// - Parameters:
    ///   - now: Current time.
    ///   - lastBreakdown: Timestamp of last successful breakdown fetch, or nil if never.
    ///   - minimumInterval: Cadence floor (default 1 hour).
    ///   - force: Manual refresh / first connection — always fetch breakdown.
    static func shouldFetchBreakdown(
        now: Date,
        lastBreakdown: Date?,
        minimumInterval: TimeInterval = breakdownMinimumInterval,
        force: Bool
    ) -> Bool {
        if force { return true }
        guard let last = lastBreakdown else { return true }
        return now.timeIntervalSince(last) >= minimumInterval
    }

    /// Whether automatic timer refresh should run, or pause for rate limiting.
    static func shouldRunAutomaticRefresh(
        now: Date,
        rateLimitedUntil: Date?
    ) -> Bool {
        guard let until = rateLimitedUntil else { return true }
        return now >= until
    }
}
