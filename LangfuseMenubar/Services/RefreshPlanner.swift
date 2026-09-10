import Foundation

/// Pure helpers deciding when sections should be fetched and whether automatic
/// refreshes may run. Per-section cadence/backoff state lives in
/// `SectionScheduler` + `ScheduleStore`; these helpers cover the shared gates.
enum RefreshPlanner {
    /// Minimum interval between automatic breakdown refreshes (4 hours).
    /// Longer cadence protects Langfuse Cloud Hobby metrics quota (100 req/day).
    static let breakdownMinimumInterval: TimeInterval = 4 * 3600

    /// Minimum interval between automatic latest-activity requests (1 hour).
    /// Activity is informative, not alerting-grade; hourly is enough and keeps
    /// the observations bucket out of the totals cadence.
    static let activityMinimumInterval: TimeInterval = 3600

    /// Whether the next refresh should include the breakdown pack.
    /// - Parameters:
    ///   - now: Current time.
    ///   - lastBreakdown: Timestamp of last successful breakdown fetch, or nil if never.
    ///   - minimumInterval: Cadence floor (default 4 hours).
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

    /// Whether automatic timer refresh should run for a given rate-limit bucket, or pause.
    static func shouldRunAutomaticRefresh(
        now: Date,
        rateLimitedUntil: Date?
    ) -> Bool {
        guard let until = rateLimitedUntil else { return true }
        return now >= until
    }
}
