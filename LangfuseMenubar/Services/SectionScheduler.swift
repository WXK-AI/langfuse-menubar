import Foundation

/// Per-section scheduling/budget record for one connection context.
struct SectionSchedule: Equatable, Sendable {
    /// Last successful fetch of this section (drives cadence + freshness UI).
    var lastSuccess: Date?
    /// Last attempt, successful or not (drives retry backoff).
    var lastAttempt: Date?
    /// No new attempt before this time (retry backoff or authoritative 429 pause).
    var nextEligibleAttempt: Date
    /// Consecutive failures since the last success (reset on success).
    var consecutiveFailures: Int

    init(
        lastSuccess: Date? = nil,
        lastAttempt: Date? = nil,
        nextEligibleAttempt: Date = .distantPast,
        consecutiveFailures: Int = 0
    ) {
        self.lastSuccess = lastSuccess
        self.lastAttempt = lastAttempt
        self.nextEligibleAttempt = nextEligibleAttempt
        self.consecutiveFailures = consecutiveFailures
    }
}

/// Request-budget preset for one client. Langfuse Cloud Hobby documents
/// ~100 Metrics-v2 requests/day shared across the whole organization, so the
/// default keeps generous headroom for other clients and manual refreshes.
enum RequestBudgetPreset: String, CaseIterable, Identifiable, Sendable {
    /// Stay well under shared quotas: totals 30 min, breakdown 6 h.
    case conservative
    /// Totals 15 min, breakdown 4 h.
    case balanced
    /// Totals 5 min, breakdown 2 h. Use on self-hosted or dedicated quota.
    case generous

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conservative: return "Conservative (shared quota)"
        case .balanced: return "Balanced"
        case .generous: return "Generous (self-hosted)"
        }
    }

    var totalsInterval: TimeInterval {
        switch self {
        case .conservative: return 30 * 60
        case .balanced: return 15 * 60
        case .generous: return 5 * 60
        }
    }

    var breakdownInterval: TimeInterval {
        switch self {
        case .conservative: return 6 * 3600
        case .balanced: return 4 * 3600
        case .generous: return 2 * 3600
        }
    }

    /// Estimated steady-state Metrics requests/day for this client
    /// (totals + 3 breakdown queries on their own cadences + ~1 activity/h).
    /// Excludes manual refreshes, wake events, and retries.
    var estimatedDailyMetricsRequests: Int {
        let totals = 86_400 / totalsInterval
        let breakdown = 3 * (86_400 / breakdownInterval)
        return Int((totals + breakdown).rounded())
    }
}

/// Pure per-section scheduling engine. Decides which sections are due and
/// applies outcomes with bounded exponential backoff; contains no AppKit and
/// no I/O, so a 24-hour simulation can drive it deterministically.
struct SectionScheduler: Sendable {
    var totalsInterval: TimeInterval
    var breakdownInterval: TimeInterval
    /// Upper bound for retry backoff.
    var maxBackoff: TimeInterval

    init(
        totalsInterval: TimeInterval = 30 * 60,
        breakdownInterval: TimeInterval = RefreshPlanner.breakdownMinimumInterval,
        maxBackoff: TimeInterval = 3600
    ) {
        self.totalsInterval = totalsInterval
        self.breakdownInterval = breakdownInterval
        self.maxBackoff = maxBackoff
    }

    init(preset: RequestBudgetPreset, maxBackoff: TimeInterval = 3600) {
        self.init(
            totalsInterval: preset.totalsInterval,
            breakdownInterval: preset.breakdownInterval,
            maxBackoff: maxBackoff
        )
    }

    private func cadence(for section: MetricsQuerySection) -> TimeInterval {
        section == .totals ? totalsInterval : breakdownInterval
    }

    /// Cadence interval for one section (public: drives the timer's next-wake
    /// computation in AppModel).
    func interval(for section: MetricsQuerySection) -> TimeInterval {
        cadence(for: section)
    }

    /// Estimated steady-state Metrics requests/day for these cadences
    /// (totals + 3 breakdown queries on their own cadence). Excludes manual
    /// refreshes, wake events, retries, and activity requests.
    var estimatedDailyMetricsRequests: Int {
        let totals = 86_400 / totalsInterval
        let breakdown = 3 * (86_400 / breakdownInterval)
        return Int((totals + breakdown).rounded())
    }

    /// Backoff after `consecutiveFailures` failures: 1m, 2m, 4m, … capped at
    /// `maxBackoff`. Deterministic (no RNG) so a 24-hour simulation and the
    /// scheduler tests are fully reproducible.
    func backoff(for section: MetricsQuerySection, consecutiveFailures: Int) -> TimeInterval {
        guard consecutiveFailures > 0 else { return 0 }
        let base = min(cadence(for: section), 60)
        let scaled = base * pow(2.0, Double(consecutiveFailures - 1))
        return min(max(scaled, 30), maxBackoff)
    }

    /// Sections due for an automatic (timer/wake/midnight/launch) fetch.
    /// A section is due when (a) it has outstanding failures and its backoff
    /// elapsed — failed sections retry promptly rather than waiting a full
    /// cadence — or (b) its cadence elapsed since last success. Authoritative
    /// pauses/backoff (`nextEligibleAttempt`) always gate the attempt, and a
    /// section that never succeeded is due once eligible.
    func dueSections(
        now: Date,
        schedules: [MetricsQuerySection: SectionSchedule],
        force: Set<MetricsQuerySection>
    ) -> Set<MetricsQuerySection> {
        var due: Set<MetricsQuerySection> = []
        for section in MetricsQuerySection.allCases {
            let schedule = schedules[section] ?? SectionSchedule()
            guard now >= schedule.nextEligibleAttempt else { continue }
            if force.contains(section) {
                due.insert(section)
                continue
            }
            // Outstanding failures: retry as soon as backoff allows.
            if schedule.consecutiveFailures > 0 {
                due.insert(section)
                continue
            }
            guard let lastSuccess = schedule.lastSuccess else {
                due.insert(section)
                continue
            }
            if now.timeIntervalSince(lastSuccess) >= cadence(for: section) {
                due.insert(section)
            }
        }
        return due
    }

    /// Apply one section outcome to its schedule. A 429 pause is authoritative
    /// (`Retry-After` or the default pause) and always wins over backoff.
    func apply(
        _ outcome: SectionFetchOutcome,
        to schedule: SectionSchedule,
        at now: Date
    ) -> SectionSchedule {
        var next = schedule
        next.lastAttempt = outcome.attemptedAt
        if outcome.succeeded {
            next.lastSuccess = outcome.attemptedAt
            next.consecutiveFailures = 0
            next.nextEligibleAttempt = .distantPast
            return next
        }
        next.consecutiveFailures += 1
        if let until = outcome.rateLimitedUntil {
            next.nextEligibleAttempt = until
        } else {
            next.nextEligibleAttempt = now.addingTimeInterval(
                backoff(for: outcome.section, consecutiveFailures: next.consecutiveFailures)
            )
        }
        return next
    }
}
