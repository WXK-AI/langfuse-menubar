import XCTest
@testable import LangfuseMenubar

// MARK: - Pure evaluator

final class ThresholdAlertEvaluatorTests: XCTestCase {
    func testFireOnEdgeOnly() {
        let warnings = ThresholdWarnings(costBreached: true, p95Breached: false, errorRateBreached: false)
        let first = ThresholdAlertEvaluator.transitions(previous: [], warnings: warnings)
        XCTAssertEqual(first.fire, [.cost])
        XCTAssertEqual(first.clear, [])
        XCTAssertEqual(first.active, [.cost])

        // Still breached — no re-fire.
        let second = ThresholdAlertEvaluator.transitions(previous: first.active, warnings: warnings)
        XCTAssertEqual(second.fire, [])
        XCTAssertEqual(second.clear, [])
        XCTAssertEqual(second.active, [.cost])
    }

    func testClearOnRecovery() {
        let previous: Set<ThresholdAlert> = [.cost, .p95Latency]
        let recovered = ThresholdWarnings(costBreached: false, p95Breached: false, errorRateBreached: false)
        let result = ThresholdAlertEvaluator.transitions(previous: previous, warnings: recovered)
        XCTAssertEqual(result.fire, [])
        XCTAssertEqual(Set(result.clear), previous)
        XCTAssertTrue(result.active.isEmpty)
    }

    func testIndependentPerAlert() {
        let previous: Set<ThresholdAlert> = [.cost]
        let warnings = ThresholdWarnings(costBreached: true, p95Breached: true, errorRateBreached: false)
        let result = ThresholdAlertEvaluator.transitions(previous: previous, warnings: warnings)
        XCTAssertEqual(result.fire, [.p95Latency])
        XCTAssertEqual(result.clear, [])
        XCTAssertEqual(result.active, [.cost, .p95Latency])

        // Cost recovers, error rate starts, p95 stays.
        let next = ThresholdWarnings(costBreached: false, p95Breached: true, errorRateBreached: true)
        let result2 = ThresholdAlertEvaluator.transitions(previous: result.active, warnings: next)
        XCTAssertEqual(result2.fire, [.errorRate])
        XCTAssertEqual(result2.clear, [.cost])
        XCTAssertEqual(result2.active, [.errorRate, .p95Latency])
    }

    func testNoThresholdsMapsToEmptyActive() {
        let result = ThresholdAlertEvaluator.transitions(previous: [], warnings: .none)
        XCTAssertEqual(result.fire, [])
        XCTAssertEqual(result.clear, [])
        XCTAssertTrue(result.active.isEmpty)
    }

    func testAlertsFromWarningsMapping() {
        let all = ThresholdWarnings(costBreached: true, p95Breached: true, errorRateBreached: true)
        XCTAssertEqual(
            ThresholdAlertEvaluator.alerts(from: all),
            [.cost, .p95Latency, .errorRate]
        )
    }
}

// MARK: - Notification content (no secrets)

final class ThresholdNotificationContentTests: XCTestCase {
    func testCostContentUsesCurrencyStyleAndNoSecrets() {
        let metrics = DailyMetrics(totalCost: 12.5)
        let content = AppModel.notificationContent(
            for: .cost,
            metrics: metrics,
            dailyCostWarning: 10,
            p95LatencyWarningMs: nil,
            errorRateWarning: nil,
            currencyStyle: .symbol
        )
        XCTAssertEqual(content.title, "Daily cost above threshold")
        XCTAssertTrue(content.body.contains("exceeds"))
        XCTAssertFalse(content.body.lowercased().contains("sk-"))
        XCTAssertFalse(content.body.lowercased().contains("pk-"))
        XCTAssertFalse(content.body.lowercased().contains("secret"))
        // Bodies are metric/threshold only — never credentials.
        XCTAssertTrue(content.body.hasPrefix("Today"))
        XCTAssertTrue(content.body.contains("exceeds"))
    }

    func testP95AndErrorRateBodies() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var metrics = DailyMetrics(
            observationCount: 100,
            p95LatencyMs: 1_500,
            errorCount: 8
        )
        metrics.health = HealthSample(
            errorCount: 8,
            totalObservations: 100,
            windowStart: now,
            windowEnd: now,
            sampledAt: now
        )
        let p95 = AppModel.notificationContent(
            for: .p95Latency,
            metrics: metrics,
            dailyCostWarning: nil,
            p95LatencyWarningMs: 1_000,
            errorRateWarning: nil,
            currencyStyle: .symbol
        )
        XCTAssertEqual(p95.title, "P95 latency above threshold")
        XCTAssertEqual(p95.body, "P95 latency 1500 ms exceeds 1000 ms.")

        let err = AppModel.notificationContent(
            for: .errorRate,
            metrics: metrics,
            dailyCostWarning: nil,
            p95LatencyWarningMs: nil,
            errorRateWarning: 0.05,
            currencyStyle: .symbol
        )
        XCTAssertEqual(err.title, "Error rate above threshold")
        XCTAssertEqual(err.body, "Error rate 8.0% exceeds 5.0%.")
    }

    func testNotificationIdentifiersAreStableAndNamespaced() {
        XCTAssertEqual(ThresholdAlert.cost.notificationIdentifier, "langfuse.threshold.cost")
        XCTAssertEqual(ThresholdAlert.p95Latency.notificationIdentifier, "langfuse.threshold.p95Latency")
        XCTAssertEqual(ThresholdAlert.errorRate.notificationIdentifier, "langfuse.threshold.errorRate")
    }
}

// MARK: - AppModel + mock notifier

@MainActor
final class ThresholdAlertAppModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: ControllableClock!
    private var keychain: InMemoryKeychainStore!
    private var api: ControllableAPIClient!
    private var notifier: MockThresholdNotifier!
    private var t0: Date!

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.threshold.alert.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        t0 = Date(timeIntervalSince1970: 1_700_000_000)
        clock = ControllableClock(now: t0)
        keychain = InMemoryKeychainStore()
        api = ControllableAPIClient()
        notifier = MockThresholdNotifier()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        clock = nil
        keychain = nil
        api = nil
        notifier = nil
        t0 = nil
        super.tearDown()
    }

    func testRefreshWithBreachPostsSanitizedAlert() async throws {
        let model = makeConfiguredModel(costWarning: 5)
        api.enqueueMetrics(.success(Self.metrics(cost: 12.34, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        await waitUntil { self.notifier.postedCount >= 1 }

        XCTAssertEqual(notifier.postedCount, 1)
        let post = try XCTUnwrap(notifier.posted.first)
        XCTAssertEqual(post.alert, .cost)
        XCTAssertEqual(post.title, "Daily cost above threshold")
        XCTAssertTrue(post.body.contains("exceeds"))
        XCTAssertFalse(post.body.contains("pk-"))
        XCTAssertFalse(post.body.contains("sk-"))
        XCTAssertFalse(post.body.lowercased().contains("secret"))
        XCTAssertGreaterThanOrEqual(notifier.authorizationRequestCount, 1)
        XCTAssertTrue(model.thresholdWarnings.costBreached)
    }

    func testNoRefireWhileStillBreached() async {
        let model = makeConfiguredModel(costWarning: 5)
        api.enqueueMetrics(.success(Self.metrics(cost: 20, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { self.notifier.postedCount >= 1 }
        XCTAssertEqual(notifier.postedCount, 1)

        api.enqueueMetrics(.success(Self.metrics(cost: 25, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 25 }
        await yieldBriefly()

        XCTAssertEqual(notifier.postedCount, 1, "Must not re-fire while breach stays active")
    }

    func testRecoveryClearsAlert() async throws {
        let model = makeConfiguredModel(costWarning: 5)
        api.enqueueMetrics(.success(Self.metrics(cost: 20, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { self.notifier.postedCount >= 1 }

        api.enqueueMetrics(.success(Self.metrics(cost: 1, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 1 }
        await waitUntil { self.notifier.clearedCount >= 1 }

        XCTAssertEqual(notifier.postedCount, 1)
        let cleared = try XCTUnwrap(notifier.clearedBatches.first)
        XCTAssertEqual(cleared, [.cost])
        XCTAssertFalse(model.thresholdWarnings.costBreached)
    }

    func testToggleOffSkipsPosts() async {
        let model = makeConfiguredModel(costWarning: 5)
        model.applyThresholdNotificationsEnabled(false)
        XCTAssertFalse(model.thresholdNotificationsEnabled)
        XCTAssertFalse(SettingsStore(defaults: defaults).thresholdNotificationsEnabled)

        api.enqueueMetrics(.success(Self.metrics(cost: 99, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        await yieldBriefly()

        XCTAssertEqual(notifier.postedCount, 0)
        // In-app badges still evaluate.
        XCTAssertTrue(model.thresholdWarnings.costBreached)
    }

    func testAuthorizationDeniedNoPostsNoCrash() async {
        notifier.authorizationGranted = false
        let model = makeConfiguredModel(costWarning: 5)

        api.enqueueMetrics(.success(Self.metrics(cost: 50, p95: 80, errors: 0, obs: 10, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        await waitUntil { self.notifier.authorizationRequestCount >= 1 }
        await yieldBriefly()

        XCTAssertEqual(notifier.postedCount, 0)
        XCTAssertTrue(model.thresholdWarnings.costBreached)
        XCTAssertEqual(model.status, .ok)
    }

    func testMultipleIndependentAlerts() async {
        let model = makeConfiguredModel(costWarning: 5, p95Warning: 100, errorRateWarning: 0.05)
        // cost 20 >= 5, p95 500 >= 100, errors 10/100 = 0.10 >= 0.05
        api.enqueueMetrics(.success(Self.metrics(cost: 20, p95: 500, errors: 10, obs: 100, now: t0)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { self.notifier.postedCount >= 3 }

        let kinds = Set(notifier.posted.map(\.alert))
        XCTAssertEqual(kinds, [.cost, .p95Latency, .errorRate])
    }

    // MARK: - Helpers

    private func makeConfiguredModel(
        costWarning: Double? = nil,
        p95Warning: Double? = nil,
        errorRateWarning: Double? = nil
    ) -> AppModel {
        let store = SettingsStore(defaults: defaults)
        store.hasCompletedOnboarding = true
        store.hostString = "https://cloud.langfuse.com"
        store.publicKey = "pk-test"
        store.displayName = "Test"
        store.dailyCostWarning = costWarning
        store.p95LatencyWarningMs = p95Warning
        store.errorRateWarning = errorRateWarning
        store.thresholdNotificationsEnabled = true

        let connectionId = store.connectionId
        let secretAccount = KeychainAccount.secretKey(connectionId: connectionId)
        try! keychain.setSecret(Data("sk-test".utf8), account: secretAccount)

        return AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLoginController(status: .disabled),
            clock: clock,
            notifier: notifier
        )
    }

    private static func metrics(
        cost: Double,
        p95: Double,
        errors: Double,
        obs: Double,
        now: Date
    ) -> DailyMetrics {
        DailyMetrics(
            totalCost: cost,
            totalTokens: 100,
            observationCount: obs,
            avgLatencyMs: 50,
            p95LatencyMs: p95,
            errorCount: errors,
            topModels: [],
            totalsRefreshedAt: now,
            modelsRefreshedAt: now,
            levelsRefreshedAt: now,
            modelsQuerySucceeded: true,
            levelsQuerySucceeded: true
        )
    }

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

final class MockThresholdNotifier: ThresholdNotifying, @unchecked Sendable {
    struct PostedAlert: Equatable {
        let alert: ThresholdAlert
        let title: String
        let body: String
    }

    var authorizationGranted: Bool = true
    private let lock = NSLock()
    private var _authorizationRequestCount = 0
    private var _posted: [PostedAlert] = []
    private var _clearedBatches: [[ThresholdAlert]] = []

    var authorizationRequestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _authorizationRequestCount
    }

    var posted: [PostedAlert] {
        lock.lock(); defer { lock.unlock() }
        return _posted
    }

    var postedCount: Int { posted.count }

    var clearedBatches: [[ThresholdAlert]] {
        lock.lock(); defer { lock.unlock() }
        return _clearedBatches
    }

    var clearedCount: Int { clearedBatches.count }

    func requestAuthorizationIfNeeded() async -> Bool {
        lock.withLock {
            _authorizationRequestCount += 1
            return authorizationGranted
        }
    }

    func reconcileAuthorization() async -> Bool {
        lock.withLock { authorizationGranted }
    }

    func postAlert(_ alert: ThresholdAlert, title: String, body: String) async {
        lock.withLock {
            _posted.append(PostedAlert(alert: alert, title: title, body: body))
        }
    }

    func clearAlerts(_ alerts: [ThresholdAlert]) async {
        lock.withLock {
            _clearedBatches.append(alerts.sorted())
        }
    }
}

private final class ControllableClock: AppClock, @unchecked Sendable {
    var instant: Date
    init(now: Date) { self.instant = now }
    func now() -> Date { instant }
}

private final class InMemoryKeychainStore: KeychainStoreing, @unchecked Sendable {
    private var storage: [String: Data] = [:]

    func setSecret(_ data: Data, account: String) throws {
        storage[account] = data
    }

    func getSecret(account: String) throws -> Data? {
        storage[account]
    }

    func deleteSecret(account: String) throws {
        storage.removeValue(forKey: account)
    }
}

private final class ControllableAPIClient: LangfuseAPIClienting, @unchecked Sendable {
    private let lock = NSLock()
    private var metricsQueue: [Result<DailyMetrics, Error>] = []
    private var activityQueue: [Result<Date?, Error>] = []

    func enqueueMetrics(_ result: Result<DailyMetrics, Error>) {
        lock.lock(); defer { lock.unlock() }
        metricsQueue.append(result)
    }

    func enqueueActivity(_ result: Result<Date?, Error>) {
        lock.lock(); defer { lock.unlock() }
        activityQueue.append(result)
    }

    func testConnection(host: String, publicKey: String, secretKey: String) async throws {}

    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date,
        options: MetricsFetchOptions
    ) async throws -> DailyMetrics {
        let item: Result<DailyMetrics, Error>? = lock.withLock {
            if metricsQueue.isEmpty { return nil }
            return metricsQueue.removeFirst()
        }
        guard let item else {
            return DailyMetrics(totalCost: 0, totalsRefreshedAt: now)
        }
        return try item.get()
    }

    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date,
        capabilities: CapabilityCache?
    ) async throws -> SectionedFetchResult {
        let item: Result<DailyMetrics, Error>? = lock.withLock {
            if metricsQueue.isEmpty { return nil }
            return metricsQueue.removeFirst()
        }
        guard let item else {
            var empty = SectionedFetchResult(
                totals: DailyMetrics(totalCost: 0, totalsRefreshedAt: now)
            )
            for section in sections {
                empty.record(.success(section, attemptedAt: now))
            }
            return empty
        }
        let metrics = try item.get()
        var result = SectionedFetchResult(
            totals: DailyMetrics(
                totalCost: metrics.totalCost,
                totalTokens: metrics.totalTokens,
                observationCount: metrics.observationCount,
                avgLatencyMs: metrics.avgLatencyMs,
                p95LatencyMs: metrics.p95LatencyMs,
                totalsRefreshedAt: now
            ),
            compatibilityDegraded: metrics.compatibilityDegraded
        )
        result.record(.success(.totals, attemptedAt: now))
        if sections.contains(.models) {
            result.topModels = metrics.modelsQuerySucceeded == true ? metrics.topModels : nil
            result.record(.success(.models, attemptedAt: now))
        }
        if sections.contains(.levels) {
            if metrics.levelsQuerySucceeded == true, let errorCount = metrics.errorCount {
                result.health = HealthSample(
                    errorCount: errorCount,
                    totalObservations: metrics.observationCount ?? 0,
                    windowStart: now,
                    windowEnd: now,
                    sampledAt: now
                )
            }
            result.record(.success(.levels, attemptedAt: now))
        }
        if sections.contains(.sparkline) {
            result.sparkline = metrics.sparklineQuerySucceeded == true ? metrics.sparkline : nil
            result.record(.success(.sparkline, attemptedAt: now))
        }
        return result
    }

    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
        let item: Result<Date?, Error>? = lock.withLock {
            if activityQueue.isEmpty { return nil }
            return activityQueue.removeFirst()
        }
        guard let item else { return nil }
        return try item.get()
    }

    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String,
        capabilities: CapabilityCache?,
        context: QueryContext?
    ) async throws -> ActivityFetchResult {
        let item: Result<Date?, Error>? = lock.withLock {
            if activityQueue.isEmpty { return nil }
            return activityQueue.removeFirst()
        }
        guard let item else { return .fetched(nil) }
        return .fetched(try item.get())
    }
}

private final class FixedLaunchAtLoginController: LaunchAtLoginControlling, @unchecked Sendable {
    var status: LaunchAtLoginStatus

    init(status: LaunchAtLoginStatus) {
        self.status = status
    }

    func setEnabled(_ enabled: Bool) throws {
        status = enabled ? .enabled : .disabled
    }
}
