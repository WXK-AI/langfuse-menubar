import XCTest
@testable import LangfuseMenubar

/// Per-section scheduling and request budgets, including deterministic 24-hour
/// simulations of healthy, old-server, repeated-5xx, partial-failure,
/// sleep/wake, restart, and manual-refresh scenarios.
final class SectionSchedulerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func schedule(_ m: [MetricsQuerySection: SectionSchedule] = [:]) -> [MetricsQuerySection: SectionSchedule] {
        m
    }

    // MARK: - Due-section logic

    func testNeverSuccessfulSectionIsAlwaysDueWhenEligible() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        let due = scheduler.dueSections(now: t0, schedules: schedule(), force: [])
        XCTAssertEqual(due, Set(MetricsQuerySection.allCases))
    }

    func testDueSectionsRespectPerSectionCadence() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        var schedules: [MetricsQuerySection: SectionSchedule] = [:]
        for section in MetricsQuerySection.allCases {
            schedules[section] = SectionSchedule(lastSuccess: t0)
        }
        // 30 min later: totals due, breakdown not.
        var due = scheduler.dueSections(now: t0.addingTimeInterval(1800), schedules: schedules, force: [])
        XCTAssertEqual(due, [.totals])
        // 4 h later: everything due.
        due = scheduler.dueSections(now: t0.addingTimeInterval(4 * 3600), schedules: schedules, force: [])
        XCTAssertEqual(due, Set(MetricsQuerySection.allCases))
    }

    func testFailingSectionDoesNotDeferHealthySiblings() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        var schedules: [MetricsQuerySection: SectionSchedule] = [:]
        // Healthy sections succeeded 4h ago; models failed recently (backoff).
        schedules[.totals] = SectionSchedule(lastSuccess: t0.addingTimeInterval(-4 * 3600))
        schedules[.levels] = SectionSchedule(lastSuccess: t0.addingTimeInterval(-4 * 3600))
        schedules[.sparkline] = SectionSchedule(lastSuccess: t0.addingTimeInterval(-4 * 3600))
        schedules[.models] = SectionSchedule(
            lastSuccess: t0.addingTimeInterval(-4 * 3600),
            lastAttempt: t0.addingTimeInterval(-60),
            nextEligibleAttempt: t0.addingTimeInterval(300), // backoff active
            consecutiveFailures: 2
        )
        let due = scheduler.dueSections(now: t0, schedules: schedules, force: [])
        XCTAssertEqual(due, [.totals, .levels, .sparkline], "models backoff must not defer siblings")
    }

    func testNoAttemptBeforeAuthoritativePause() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        let until = t0.addingTimeInterval(900)
        var s = SectionSchedule(lastSuccess: t0.addingTimeInterval(-86_400))
        s.nextEligibleAttempt = until
        let due = scheduler.dueSections(
            now: t0.addingTimeInterval(600),
            schedules: [.totals: s],
            force: [.totals] // even a manual force must not beat the pause
        )
        // dueSections itself honors nextEligibleAttempt before force.
        XCTAssertFalse(due.contains(.totals))
    }

    // MARK: - Outcome application

    func testSuccessResetsFailuresAndAdvances() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        var s = SectionSchedule(lastAttempt: t0, nextEligibleAttempt: t0.addingTimeInterval(600), consecutiveFailures: 3)
        s = scheduler.apply(.success(.models, attemptedAt: t0), to: s, at: t0)
        XCTAssertEqual(s.consecutiveFailures, 0)
        XCTAssertEqual(s.lastSuccess, t0)
        XCTAssertEqual(s.nextEligibleAttempt, .distantPast)
    }

    func testRateLimitPauseIsAuthoritative() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600)
        let until = t0.addingTimeInterval(1800)
        let s = scheduler.apply(
            .failure(.totals, attemptedAt: t0, error: .rateLimited(retryAfter: until), rateLimitedUntil: until),
            to: SectionSchedule(),
            at: t0
        )
        XCTAssertEqual(s.nextEligibleAttempt, until)
        XCTAssertEqual(s.consecutiveFailures, 1)
    }

    func testBackoffGrowsExponentiallyAndIsCapped() {
        let scheduler = SectionScheduler(totalsInterval: 1800, breakdownInterval: 4 * 3600, maxBackoff: 3600)
        var s = SectionSchedule()
        var previousDelay: TimeInterval = 0
        for _ in 1...6 {
            s = scheduler.apply(
                .failure(.models, attemptedAt: t0, error: .httpStatus(500, nil)),
                to: s,
                at: t0
            )
            let delay = s.nextEligibleAttempt.timeIntervalSince(t0)
            XCTAssertGreaterThan(delay, 0)
            XCTAssertLessThanOrEqual(delay, 3600, "backoff must stay capped")
            XCTAssertGreaterThanOrEqual(delay, previousDelay, "backoff grows monotonically")
            previousDelay = delay
        }
        XCTAssertEqual(s.consecutiveFailures, 6)
        XCTAssertEqual(previousDelay, 1920, "1m → 2m → 4m → 8m → 16m → 32m (cap 60m not yet hit)")
    }

    // MARK: - 24-hour deterministic simulations

    /// Drive the scheduler over 24 simulated hours with 5-minute timer ticks
    /// and a scripted outcome generator; returns per-section request counts.
    private func simulate24h(
        preset: RequestBudgetPreset,
        outcome: (MetricsQuerySection, Date, Int) -> SectionFetchOutcome
    ) -> [MetricsQuerySection: Int] {
        let scheduler = SectionScheduler(preset: preset)
        var schedules: [MetricsQuerySection: SectionSchedule] = [:]
        var requests: [MetricsQuerySection: Int] = [:]
        var now = t0
        let end = t0.addingTimeInterval(86_400)
        var tick = 0
        while now < end {
            let due = scheduler.dueSections(now: now, schedules: schedules, force: [])
            for section in due.sorted(by: { $0.rawValue < $1.rawValue }) {
                requests[section, default: 0] += 1
                let result = outcome(section, now, requests[section, default: 1] - 1)
                let current = schedules[section] ?? SectionSchedule()
                schedules[section] = scheduler.apply(result, to: current, at: now)
            }
            tick += 1
            now = t0.addingTimeInterval(TimeInterval(tick) * 300)
        }
        return requests
    }

    func testHealthyClientStaysWithinBudget() {
        let requests = simulate24h(preset: .conservative) { section, now, _ in
            .success(section, attemptedAt: now)
        }
        XCTAssertEqual(requests[.totals], 48)
        XCTAssertEqual(requests[.models], 4)
        XCTAssertEqual(requests[.levels], 4)
        XCTAssertEqual(requests[.sparkline], 4)
        let total = requests.values.reduce(0, +)
        XCTAssertLessThanOrEqual(total, 66, "healthy conservative client stays near the 100/day shared allowance")
    }

    func testGenerousPresetBudget() {
        let requests = simulate24h(preset: .generous) { section, now, _ in
            .success(section, attemptedAt: now)
        }
        XCTAssertEqual(requests[.totals], 288)
        XCTAssertEqual(requests[.models], 12)
    }

    func testRepeated5xxNeverExceedsBackoffCeiling() {
        let requests = simulate24h(preset: .conservative) { section, now, _ in
            .failure(section, attemptedAt: now, error: .httpStatus(500, nil))
        }
        for (section, count) in requests {
            XCTAssertLessThanOrEqual(
                count, 30,
                "\(section) attempted \(count)×/day under constant failure — backoff must bound retries"
            )
        }
    }

    func testPartialFailureKeepsHealthySectionsOnCadence() {
        // Models always fails; everything else succeeds.
        let requests = simulate24h(preset: .conservative) { section, now, _ in
            if section == .models {
                return .failure(section, attemptedAt: now, error: .httpStatus(500, nil))
            }
            return .success(section, attemptedAt: now)
        }
        XCTAssertEqual(requests[.totals], 48, "healthy sections keep their cadence")
        XCTAssertEqual(requests[.levels], 4)
        XCTAssertEqual(requests[.sparkline], 4)
        XCTAssertLessThanOrEqual(requests[.models] ?? 0, 30, "failing section is bounded by backoff")
    }

    func testRateLimitedSectionPausesUntilResumeWithoutRequests() {
        let until = t0.addingTimeInterval(3600)
        var requestsBeforeResume = 0
        var requestsAfterResume = 0
        let scheduler = SectionScheduler(preset: .conservative)
        var schedules: [MetricsQuerySection: SectionSchedule] = [:]
        var now = t0
        let end = t0.addingTimeInterval(86_400)
        var tick = 0
        while now < end {
            let due = scheduler.dueSections(now: now, schedules: schedules, force: [])
            for section in due.sorted(by: { $0.rawValue < $1.rawValue }) {
                let outcome: SectionFetchOutcome
                if section == .totals, now < until {
                    outcome = .failure(section, attemptedAt: now, error: .rateLimited(retryAfter: until), rateLimitedUntil: until)
                    if section == .totals { requestsBeforeResume += 1 }
                } else {
                    outcome = .success(section, attemptedAt: now)
                    if section == .totals { requestsAfterResume += 1 }
                }
                let current = schedules[section] ?? SectionSchedule()
                schedules[section] = scheduler.apply(outcome, to: current, at: now)
            }
            tick += 1
            now = t0.addingTimeInterval(TimeInterval(tick) * 300)
        }
        // The first 429 happens once; after that the section stays silent until
        // the authoritative resume time.
        XCTAssertEqual(requestsBeforeResume, 1, "no requests may be sent while the 429 pause is active")
        XCTAssertGreaterThan(requestsAfterResume, 0, "the section resumes after Retry-After")
    }

    func testRestartKeepsPauseDeadlines() throws {
        let suite = "langfuse.menubar.scheduler.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let context = QueryContext(
            connectionID: UUID(),
            normalizedHost: "https://example.test",
            publicKey: "pk",
            timeZoneIdentifier: "UTC",
            dayStart: t0,
            dayEnd: t0.addingTimeInterval(86_400),
            credentialRevision: 0
        )
        let until = t0.addingTimeInterval(3600)
        let store = ScheduleStore(userDefaults: defaults)
        store.apply(
            .failure(.totals, attemptedAt: t0, error: .rateLimited(retryAfter: until), rateLimitedUntil: until),
            context: context,
            scheduler: SectionScheduler(),
            at: t0
        )

        // "Restart": a fresh store on the same suite sees the same pause.
        let reloaded = ScheduleStore(userDefaults: defaults)
        let schedule = reloaded.schedule(for: .totals, context: context)
        XCTAssertEqual(schedule.nextEligibleAttempt, until)
        XCTAssertEqual(schedule.consecutiveFailures, 1)

        reloaded.clearAll()
        XCTAssertEqual(reloaded.schedule(for: .totals, context: context).nextEligibleAttempt, .distantPast)
    }

    func testSleepWakeDoesNotBurst() {
        // Simulate a 3-hour sleep: the machine ticks, then wakes 3h later.
        // Only sections past their cadence become due once — no catch-up burst.
        let scheduler = SectionScheduler(preset: .conservative)
        var schedules: [MetricsQuerySection: SectionSchedule] = [:]
        for section in MetricsQuerySection.allCases {
            schedules[section] = SectionSchedule(lastSuccess: t0)
        }
        let wakeAt = t0.addingTimeInterval(3 * 3600)
        let due = scheduler.dueSections(now: wakeAt, schedules: schedules, force: [])
        XCTAssertEqual(due, [.totals], "after 3h only totals is past its 30-min cadence")
        XCTAssertFalse(due.contains(.models), "breakdown (6h) must not fire early after wake")
    }

    func testManualRefreshForceStillHonorsBackoff() {
        let scheduler = SectionScheduler(preset: .conservative)
        var s = SectionSchedule(lastSuccess: t0)
        s.nextEligibleAttempt = t0.addingTimeInterval(600)
        let due = scheduler.dueSections(
            now: t0.addingTimeInterval(60),
            schedules: [.models: s],
            force: Set(MetricsQuerySection.allCases)
        )
        XCTAssertFalse(due.contains(.models), "force must not override an authoritative pause/backoff")
    }
}
