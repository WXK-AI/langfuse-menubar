import Foundation

/// Which Metrics queries a single fetch issues. Cases are per-section so one
/// section's failure or pause never blocks the others.
enum MetricsQuerySection: String, Sendable, CaseIterable, Equatable {
    case totals
    case models
    case levels
    case sparkline

    /// Minimum automatic cadence per section. Totals follow the user interval;
    /// breakdown sections stay on a slower cadence to protect Metrics-API quota.
    var minimumAutomaticInterval: TimeInterval {
        switch self {
        case .totals:
            return 0
        case .models, .levels, .sparkline:
            return RefreshPlanner.breakdownMinimumInterval
        }
    }
}

/// Per-section outcome of one fetch pass. `error` is nil on success; `rateLimitedUntil`
/// carries the authoritative bucket resume time when the server answered 429.
struct SectionFetchOutcome: Equatable, Sendable {
    let section: MetricsQuerySection
    /// When this attempt started (drives `lastAttempt`).
    let attemptedAt: Date
    var error: AppError?
    var rateLimitedUntil: Date?

    var succeeded: Bool { error == nil }

    static func success(_ section: MetricsQuerySection, attemptedAt: Date) -> SectionFetchOutcome {
        SectionFetchOutcome(section: section, attemptedAt: attemptedAt, error: nil, rateLimitedUntil: nil)
    }

    static func failure(
        _ section: MetricsQuerySection,
        attemptedAt: Date,
        error: AppError,
        rateLimitedUntil: Date? = nil
    ) -> SectionFetchOutcome {
        SectionFetchOutcome(section: section, attemptedAt: attemptedAt, error: error, rateLimitedUntil: rateLimitedUntil)
    }
}

/// Typed result of one metrics fetch: successful sections carry values and
/// timestamps; failed sections carry their failure class and any 429 pause.
/// A 429 on one optional section no longer discards the others.
struct SectionedFetchResult: Equatable, Sendable {
    /// Required totals values; nil when the totals request itself failed.
    var totals: DailyMetrics?
    var topModels: [ModelCost]?
    var health: HealthSample?
    var sparkline: [DailyCostPoint]?
    /// Totals answered only the cost-only compatibility query (older server).
    var compatibilityDegraded: Bool
    /// Models section answered only the legacy cost-only query (no token usage).
    var modelsCompatibilityDegraded: Bool
    private(set) var outcomes: [MetricsQuerySection: SectionFetchOutcome]

    init(
        totals: DailyMetrics? = nil,
        topModels: [ModelCost]? = nil,
        health: HealthSample? = nil,
        sparkline: [DailyCostPoint]? = nil,
        compatibilityDegraded: Bool = false,
        modelsCompatibilityDegraded: Bool = false,
        outcomes: [MetricsQuerySection: SectionFetchOutcome] = [:]
    ) {
        self.totals = totals
        self.topModels = topModels
        self.health = health
        self.sparkline = sparkline
        self.compatibilityDegraded = compatibilityDegraded
        self.modelsCompatibilityDegraded = modelsCompatibilityDegraded
        self.outcomes = outcomes
    }

    var requestedSections: Set<MetricsQuerySection> { Set(outcomes.keys) }

    func outcome(for section: MetricsQuerySection) -> SectionFetchOutcome? {
        outcomes[section]
    }

    var requestedBreakdown: Bool {
        outcomes.keys.contains { $0 != .totals }
    }

    /// Latest authoritative 429 resume time across sections that rate-limited.
    /// The Metrics bucket is shared, so several sections can each receive a
    /// deadline; resuming at the earliest one would fire new requests into a
    /// bucket that is still paused by a later deadline.
    var rateLimitedUntil: Date? {
        outcomes.values.compactMap(\.rateLimitedUntil).max()
    }

    /// Cancellation is never a section failure — it aborts the whole refresh.
    var isCancelled: Bool {
        outcomes.values.contains {
            if case .cancelled? = $0.error { return true }
            return false
        }
    }

    mutating func record(_ outcome: SectionFetchOutcome) {
        outcomes[outcome.section] = outcome
    }

    /// Map raw thrown errors into per-section outcomes, preserving failure class:
    /// 429 → rateLimited (with resume), cancellation → cancelled, everything else
    /// passes through `AppError.map` untouched.
    static func outcome(
        for section: MetricsQuerySection,
        attemptedAt: Date,
        error: Error
    ) -> SectionFetchOutcome {
        let mapped = AppError.map(error)
        if case .rateLimited(let retryAfter) = mapped {
            return .failure(section, attemptedAt: attemptedAt, error: mapped, rateLimitedUntil: retryAfter)
        }
        return .failure(section, attemptedAt: attemptedAt, error: mapped)
    }
}
