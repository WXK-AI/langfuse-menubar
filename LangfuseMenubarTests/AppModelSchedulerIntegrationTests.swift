import XCTest
@testable import LangfuseMenubar

/// AppModel + scheduler integration tests for the September 9, 2026 fix review
/// items 3, 4, 7, 8, 9, 10: shared-bucket pause enforcement across every entry
/// point, midnight reconciliation while paused, successful-secondary merge on
/// totals failure, timer/preset scheduling agreement, and notification
/// transition reliability. These drive the production dispatch paths (refresh,
/// midnight handler, wake handler, timer tick) through a scripted API double —
/// no preassembled SectionedFetchResult bypasses the dispatch logic.
@MainActor
final class AppModelSchedulerIntegrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: ControllableClock!
    private var keychain: InMemoryKeychainStore!
    private var api: RecordingSectionedAPIClient!
    private var notifier: SuspendableThresholdNotifier!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.scheduler.integration.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        clock = ControllableClock(now: t0)
        keychain = InMemoryKeychainStore()
        api = RecordingSectionedAPIClient()
        notifier = SuspendableThresholdNotifier()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeModel(requestBudget: RequestBudgetPreset = .conservative,
                           refreshInterval: RefreshInterval = .thirty,
                           costWarning: Double? = nil) -> AppModel {
        let store = SettingsStore(defaults: defaults)
        var config = store.loadConnection()
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = "pk-test"
        store.saveConnection(config)
        store.hasCompletedOnboarding = true
        store.requestBudget = requestBudget
        store.refreshInterval = refreshInterval
        store.dailyCostWarning = costWarning
        try! keychain.setSecret(
            Data("sk-test".utf8),
            account: KeychainAccount.secretKey(connectionId: config.id)
        )
        return AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLogin(status: .disabled),
            clock: clock,
            scheduleStore: ScheduleStore(userDefaults: defaults),
            notifier: notifier
        )
    }

    private func successResult(cost: Double, at date: Date, models: Bool = true) -> SectionedFetchResult {
        var result = SectionedFetchResult(
            totals: DailyMetrics(totalCost: cost, totalTokens: 100, observationCount: 5,
                                 totalsRefreshedAt: date)
        )
        result.record(.success(.totals, attemptedAt: date))
        if models {
            result.topModels = [ModelCost(name: "gpt-4", cost: cost / 2)]
            result.record(.success(.models, attemptedAt: date))
            result.health = HealthSample(errorCount: 0, totalObservations: 5,
                                         windowStart: date, windowEnd: date.addingTimeInterval(86_400),
                                         sampledAt: date)
            result.record(.success(.levels, attemptedAt: date))
            result.sparkline = [DailyCostPoint(day: date, cost: cost)]
            result.record(.success(.sparkline, attemptedAt: date))
        }
        return result
    }

    // MARK: - Item 3: bucket pause is authoritative for every entry point

    /// Manual refresh during an active shared-bucket 429 pause must not issue
    /// any request.
    func testManualRefreshDuringSharedPauseIssuesNoRequest() async {
        let model = makeModel()
        api.enqueue(successResult(cost: 5, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        // Totals 429 with Retry-After → shared bucket paused.
        let until = t0.addingTimeInterval(3_600)
        api.enqueueFailure(AppError.rateLimited(retryAfter: until))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        // Manual refresh while paused: no request may leave.
        let callsAtPause = api.totalCalls
        model.refresh() // manual entry point
        await yieldBriefly()
        XCTAssertEqual(api.totalCalls, callsAtPause, "manual refresh must not bypass the bucket pause")
        XCTAssertEqual(model.status, .rateLimited(until: until))

        // Forced/save-style entry point is equally bound.
        model.invalidateAndRefresh(forceBreakdown: true)
        await yieldBriefly()
        XCTAssertEqual(api.totalCalls, callsAtPause, "forced refresh must not bypass the bucket pause")
    }

    /// Startup launch path during a persisted bucket pause must not request.
    func testStartupDuringPersistedPauseIssuesNoRequest() async {
        let model = makeModel()
        api.enqueue(successResult(cost: 5, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        let until = t0.addingTimeInterval(3_600)
        api.enqueueFailure(AppError.rateLimited(retryAfter: until))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        // Simulate a restart: a fresh AppModel over the same persisted schedule
        // store must immediately honor the stored bucket deadline.
        let store = SettingsStore(defaults: defaults)
        var config = store.loadConnection()
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = "pk-test"
        store.saveConnection(config)
        store.hasCompletedOnboarding = true
        let restarted = AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLogin(status: .disabled),
            clock: clock,
            scheduleStore: ScheduleStore(userDefaults: defaults),
            notifier: notifier
        )
        let callsAtRestart = api.totalCalls
        restarted.refresh(forceBreakdown: true) // launch path
        await yieldBriefly()
        XCTAssertEqual(api.totalCalls, callsAtRestart, "startup must honor the persisted bucket pause")

        // And it still reports the paused state.
        if case .rateLimited(let resumedAt) = restarted.status {
            XCTAssertEqual(resumedAt, until)
        } else {
            XCTFail("Expected rateLimited status after restart, got \(restarted.status)")
        }
    }

    /// Only the latest outstanding deadline governs: an earlier 429 followed by
    /// a later one keeps the bucket paused until the later deadline.
    func testLatestOutstandingDeadlineWins() async {
        let model = makeModel()
        let early = t0.addingTimeInterval(600)
        let late = t0.addingTimeInterval(3_600)

        var first = successResult(cost: 1, at: t0)
        first.record(.failure(.models, attemptedAt: t0, error: .rateLimited(retryAfter: early), rateLimitedUntil: early))
        api.enqueue(first)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.metricsRateLimitedUntil == early }

        var second = successResult(cost: 2, at: t0)
        second.record(.failure(.sparkline, attemptedAt: t0, error: .rateLimited(retryAfter: late), rateLimitedUntil: late))
        api.enqueue(second)
        api.enqueueActivity(.fetched(nil))
        clock.instant = early // the early deadline has passed
        model.refresh(forceBreakdown: true)
        await waitUntil { model.metricsRateLimitedUntil == late }

        // While `late` is outstanding, no request goes out even though the
        // early deadline expired.
        let calls = api.totalCalls
        model.refresh()
        await yieldBriefly()
        XCTAssertEqual(api.totalCalls, calls, "later deadline must still gate the bucket")

        // After `late` expires, work resumes.
        clock.instant = late
        api.enqueue(successResult(cost: 3, at: clock.instant!))
        api.enqueueActivity(.fetched(nil))
        model.refresh()
        await waitUntil { model.snapshot.todayCost == 3 }
        XCTAssertEqual(model.status, .ok)
    }

    // MARK: - Item 4: midnight reconciliation while paused

    /// A 429 pause extending past midnight: the midnight handler must reset
    /// yesterday's display without issuing any request.
    func testMidnightWhilePausedResetsDisplayWithoutRequests() async {
        let model = makeModel()
        api.enqueue(successResult(cost: 42, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 42)
        XCTAssertFalse(model.snapshot.metrics.topModels.isEmpty)

        // A pause that extends well past midnight.
        let pauseUntil = t0.addingTimeInterval(86_400 + 3_600)
        api.enqueueFailure(AppError.rateLimited(retryAfter: pauseUntil))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        // Cross midnight while paused.
        clock.instant = t0.addingTimeInterval(86_400 + 5)
        let callsAtMidnight = api.totalCalls
        model.handleMidnightForTesting()
        await yieldBriefly()

        XCTAssertEqual(api.totalCalls, callsAtMidnight, "no request may be issued while paused")
        XCTAssertNil(model.snapshot.todayCost, "yesterday's cost must not linger as today's")
        XCTAssertTrue(model.snapshot.metrics.topModels.isEmpty, "yesterday's models must not linger")
        XCTAssertNil(model.snapshot.metrics.health, "yesterday's health must not linger")

        // Same for the wake path.
        model.handleWakeForTesting()
        await yieldBriefly()
        XCTAssertEqual(api.totalCalls, callsAtMidnight)
        XCTAssertNil(model.snapshot.todayCost)
    }

    /// Timer tick crossing midnight while paused also reconciles the day.
    func testTimerTickMidnightWhilePausedReconcilesDay() async {
        let model = makeModel()
        api.enqueue(successResult(cost: 42, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        let pauseUntil = t0.addingTimeInterval(86_400 + 3_600)
        api.enqueueFailure(AppError.rateLimited(retryAfter: pauseUntil))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        clock.instant = t0.addingTimeInterval(86_400 + 10)
        let calls = api.totalCalls
        model.timerTickForTesting()
        await yieldBriefly()

        XCTAssertEqual(api.totalCalls, calls)
        XCTAssertNil(model.snapshot.todayCost, "tick across midnight while paused must reconcile the day")
    }

    // MARK: - Item 7: totals failure keeps successful secondary values

    /// Totals 500 + healthy models/levels/chart: the secondary values land and
    /// the totals failure is reported, with each outcome applied to its
    /// schedule exactly once.
    func testTotalsFailureMergesSuccessfulSecondaries() async throws {
        let model = makeModel()
        // Seed previous secondary data.
        api.enqueue(successResult(cost: 5, at: t0, models: false))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        let attemptAt = t0.addingTimeInterval(120)
        clock.instant = attemptAt
        var partial = SectionedFetchResult()
        partial.record(.failure(.totals, attemptedAt: attemptAt, error: .httpStatus(500, nil)))
        partial.topModels = [ModelCost(name: "claude", cost: 7)]
        partial.record(.success(.models, attemptedAt: attemptAt))
        partial.health = HealthSample(errorCount: 1, totalObservations: 4,
                                       windowStart: attemptAt, windowEnd: attemptAt.addingTimeInterval(86_400),
                                       sampledAt: attemptAt)
        partial.record(.success(.levels, attemptedAt: attemptAt))
        partial.sparkline = [DailyCostPoint(day: attemptAt, cost: 3)]
        partial.record(.success(.sparkline, attemptedAt: attemptAt))
        api.enqueue(partial)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .error("Server returned HTTP 500.") }

        // Successful secondaries landed.
        XCTAssertEqual(model.snapshot.metrics.topModels.first?.name, "claude")
        XCTAssertEqual(model.snapshot.metrics.errorCount, 1)
        XCTAssertEqual(model.snapshot.metrics.sparkline.count, 1)
        // Old totals retained, marked stale.
        XCTAssertEqual(model.snapshot.todayCost, 5)
        XCTAssertTrue(model.isStale)

        // Totals failure applied exactly once (no doubled failure count).
        let totalsSchedule = model.scheduleStore.schedule(for: .totals, context: model.currentContext())
        XCTAssertEqual(totalsSchedule.consecutiveFailures, 1, "failure must be applied once")
        // Successful sections advanced their schedules.
        let modelsSchedule = model.scheduleStore.schedule(for: .models, context: model.currentContext())
        XCTAssertEqual(modelsSchedule.lastSuccess, attemptAt)
        XCTAssertEqual(modelsSchedule.consecutiveFailures, 0)
    }

    // MARK: - Item 8: timer/preset agreement

    /// nextTimerWakeInterval must honor the *faster* of interval and budget:
    /// a five-minute budget with a 30-minute interval wakes in ~5 minutes, and
    /// a one-minute interval with the conservative budget wakes in ~1 minute.
    func testTimerWakeAgreesWithIntervalAndBudget() throws {
        let generousModel = makeModel(requestBudget: .generous, refreshInterval: .thirty)
        // Establish a successful totals at t0 so the next wake is cadence-bound.
        api.enqueue(successResult(cost: 1, at: t0))
        api.enqueueActivity(.fetched(nil))
        generousModel.refresh(forceBreakdown: true)
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 0.1)
        let wake = generousModel.nextTimerWakeInterval(now: t0)
        XCTAssertNotNil(wake)
        XCTAssertLessThanOrEqual(try XCTUnwrap(wake), 5 * 60 + 1,
                                 "generous budget must not be starved by the 30-min interval")

        // Fast interval, slow budget: wake bounded by the user interval; the
        // breakdown cadence (6h conservative) must not stretch the wake.
        let fastIntervalModel = makeModel(requestBudget: .conservative, refreshInterval: .one)
        let wake2 = try XCTUnwrap(fastIntervalModel.nextTimerWakeInterval(now: t0))
        XCTAssertLessThanOrEqual(wake2, 60 + 1, "1-minute interval must keep waking every minute")
    }

    /// A bucket pause expiring inside the interval is itself a due operation.
    func testTimerWakeHonorsPauseExpiry() throws {
        let model = makeModel(requestBudget: .conservative, refreshInterval: .thirty)
        let pauseUntil = t0.addingTimeInterval(700)
        let context = model.currentContext(now: t0)
        model.scheduleStore.recordMetricsBucketPause(until: pauseUntil, context: context)
        let wake = try XCTUnwrap(model.nextTimerWakeInterval(now: t0))
        XCTAssertEqual(wake, 700, accuracy: 1, "timer must wake when the pause expires")
    }

    /// The estimates are derived from actual dispatch cadences, split by bucket.
    func testRequestEstimatesAreSplitByBucket() {
        let model = makeModel(requestBudget: .conservative)
        // Conservative: totals 30min (48/day) + 3 breakdown sections at 6h (12/day) = 60.
        XCTAssertEqual(model.estimatedDailyMetricsRequests, 60)
        XCTAssertEqual(model.estimatedDailyActivityRequests, 24)
        XCTAssertEqual(model.estimatedDailyRequests, 84)
    }

    // MARK: - Item 9: notification transitions

    /// Disabling notifications while an authorization prompt is pending must
    /// prevent the post that resolves afterwards.
    func testDisableDuringDelayedAuthorizationSuppressesPost() async throws {
        notifier.armSuspension()
        let model = makeModel(costWarning: 5)
        model.applyThresholdNotificationsEnabled(true)
        await yieldBriefly()

        // Breach a cost threshold; the authorization prompt hangs.
        api.enqueue(successResult(cost: 99, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { self.notifier.authorizationStarted }
        await waitUntil { model.status == .ok }

        // Disable while the prompt is still hanging.
        model.applyThresholdNotificationsEnabled(false)
        self.notifier.resumeAuthorization(granted: true)
        await yieldBriefly()

        XCTAssertEqual(notifier.postedCount, 0, "post after disable must be suppressed")
    }

    /// A superseding refresh while a post is pending (still breached) must not
    /// lose the notification: the next evaluation re-fires the edge.
    func testSupersededPendingPostIsRedeliveredOnNextEvaluation() async throws {
        notifier.armSuspension()
        let model = makeModel(costWarning: 5)
        model.applyThresholdNotificationsEnabled(true)
        await yieldBriefly()

        // First breach: authorization hangs.
        api.enqueue(successResult(cost: 50, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        await waitUntil { self.notifier.authorizationStarted }

        // Supersede: a newer refresh arrives while the post is still pending.
        clock.instant = t0.addingTimeInterval(60)
        api.enqueue(successResult(cost: 60, at: clock.instant!))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 60 }

        // The pending transition resolves and is dropped (superseded)…
        self.notifier.resumeAuthorization(granted: true)
        await yieldBriefly()

        // …but the breach is still active, and the next evaluation re-fires.
        clock.instant = t0.addingTimeInterval(120)
        api.enqueue(successResult(cost: 65, at: clock.instant!))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 65 }
        await waitUntil { self.notifier.postedCount >= 1 }

        XCTAssertGreaterThanOrEqual(notifier.postedCount, 1, "superseded pending post must be retried")
    }

    // MARK: - Item 10: permission state publication

    /// The resolved permission is published and updates without a restart.
    func testPermissionStatePublishedOnEnableAndDenied() async throws {
        notifier.authorizationGranted = false
        let model = makeModel()

        model.applyThresholdNotificationsEnabled(true)
        await waitUntil { model.notificationPermissionGranted == false }

        // Granted later (System Settings change): reconciliation picks it up.
        notifier.authorizationGranted = true
        model.reconcileNotificationPermission()
        await waitUntil { model.notificationPermissionGranted == true }
    }

    // MARK: - Helpers

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 2.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Condition not met within \(timeout)s", file: file, line: line)
    }

    private func yieldBriefly() async {
        for _ in 0..<12 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

// MARK: - Test doubles

private final class ControllableClock: AppClock, @unchecked Sendable {
    var instant: Date?
    init(now: Date) { instant = now }
    func now() -> Date { instant ?? Date() }
}

private final class InMemoryKeychainStore: KeychainStoreing, @unchecked Sendable {
    private var storage: [String: Data] = [:]
    func setSecret(_ data: Data, account: String) throws { storage[account] = data }
    func getSecret(account: String) throws -> Data? { storage[account] }
    func deleteSecret(account: String) throws { storage.removeValue(forKey: account) }
}

private final class FixedLaunchAtLogin: LaunchAtLoginControlling, @unchecked Sendable {
    var status: LaunchAtLoginStatus
    init(status: LaunchAtLoginStatus) { self.status = status }
    func setEnabled(_ enabled: Bool) throws { status = enabled ? .enabled : .disabled }
}

/// API double that records every call; enqueued results are returned in order.
private final class RecordingSectionedAPIClient: LangfuseAPIClienting, @unchecked Sendable {
    private let lock = NSLock()
    private enum Item {
        case value(SectionedFetchResult)
        case failure(Error)
    }
    private var queue: [Item] = []
    private var activityQueue: [ActivityFetchResult] = []
    private(set) var sectionCalls: [Set<MetricsQuerySection>] = []
    private var activityCount = 0

    var totalCalls: Int {
        lock.lock(); defer { lock.unlock() }
        return sectionCalls.count + activityCount
    }

    func enqueue(_ result: SectionedFetchResult) {
        lock.lock(); defer { lock.unlock() }
        queue.append(.value(result))
    }

    func enqueueFailure(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        queue.append(.failure(error))
    }

    func enqueueActivity(_ result: ActivityFetchResult) {
        lock.lock(); defer { lock.unlock() }
        activityQueue.append(result)
    }

    func testConnection(host: String, publicKey: String, secretKey: String) async throws {}

    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date,
        capabilities: CapabilityCache?
    ) async throws -> SectionedFetchResult {
        let item: Item? = lock.withLock {
            sectionCalls.append(sections)
            return queue.isEmpty ? nil : queue.removeFirst()
        }
        guard let item else { return SectionedFetchResult() }
        switch item {
        case .value(let result):
            return result
        case .failure(let error):
            throw error
        }
    }

    func fetchDailyMetrics(
        host: String, publicKey: String, secretKey: String, now: Date, options: MetricsFetchOptions
    ) async throws -> DailyMetrics {
        DailyMetrics.empty
    }

    func fetchLatestActivity(host: String, publicKey: String, secretKey: String) async throws -> Date? { nil }

    func fetchActivityCore(
        host: String, publicKey: String, secretKey: String,
        capabilities: CapabilityCache?, context: QueryContext?
    ) async throws -> ActivityFetchResult {
        let item: ActivityFetchResult? = lock.withLock {
            activityCount += 1
            return activityQueue.isEmpty ? nil : activityQueue.removeFirst()
        }
        return item ?? .fetched(nil)
    }
}

/// Notifier whose next authorization request can be armed to hang mid-prompt,
/// so tests can disable notifications / supersede work while the await is in
/// flight, then resolve it.
private final class SuspendableThresholdNotifier: ThresholdNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var _authorizationStarted = false
    private var _posted: [ThresholdAlert] = []
    private var _cleared: [[ThresholdAlert]] = []
    private var suspendContinuation: CheckedContinuation<Void, Never>?
    /// When true, the next authorization request hangs until resumed.
    private var armed = false

    var authorizationGranted: Bool = true

    var authorizationStarted: Bool {
        lock.lock(); defer { lock.unlock() }
        return _authorizationStarted
    }

    var postedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _posted.count
    }

    var clearedBatches: [[ThresholdAlert]] {
        lock.lock(); defer { lock.unlock() }
        return _cleared
    }

    /// Arm the next `requestAuthorizationIfNeeded` to hang until resumed.
    func armSuspension() {
        lock.lock()
        armed = true
        _authorizationStarted = false
        lock.unlock()
    }

    /// Resolve a hanging authorization with the given grant and wake it.
    func resumeAuthorization(granted: Bool) {
        lock.lock()
        authorizationGranted = granted
        armed = false
        let cont = suspendContinuation
        suspendContinuation = nil
        lock.unlock()
        cont?.resume()
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        let shouldHang: Bool = lock.withLock {
            _authorizationStarted = true
            if armed {
                armed = false
                return true
            }
            return false
        }
        if shouldHang {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.lock()
                suspendContinuation = cont
                lock.unlock()
            }
        }
        lock.lock(); defer { lock.unlock() }
        return authorizationGranted
    }

    func reconcileAuthorization() async -> Bool {
        lock.lock(); defer { lock.unlock() }
        return authorizationGranted
    }

    func postAlert(_ alert: ThresholdAlert, title: String, body: String) async {
        lock.lock()
        _posted.append(alert)
        lock.unlock()
    }

    func clearAlerts(_ alerts: [ThresholdAlert]) async {
        lock.lock()
        _cleared.append(alerts.sorted())
        lock.unlock()
    }
}
