import XCTest
@testable import LangfuseMenubar

/// Sectioned fetch contract: one section's 429 or failure never discards the
/// other sections, successful sections apply promptly, and the affected bucket
/// pauses with the authoritative Retry-After.
@MainActor
final class SectionedFetchTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: ControllableClock!
    private var keychain: InMemoryKeychainStore!
    private var api: SectionedAPIClient!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.sectioned.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        clock = ControllableClock(now: t0)
        keychain = InMemoryKeychainStore()
        api = SectionedAPIClient()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeModel() -> AppModel {
        let store = SettingsStore(defaults: defaults)
        var config = store.loadConnection()
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = "pk-test"
        store.saveConnection(config)
        store.hasCompletedOnboarding = true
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
            scheduleStore: ScheduleStore(userDefaults: defaults)
        )
    }

    /// Totals + models succeed, chart 429: totals and models update, the
    /// previous chart is preserved with a stale state, and the pause honors
    /// Retry-After.
    func testChart429PreservesTotalsModelsAndPreviousChart() async {
        let model = makeModel()

        // Seed a full success including a chart.
        var seed = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 5, totalsRefreshedAt: t0)
        )
        seed.record(.success(.totals, attemptedAt: t0))
        seed.topModels = [ModelCost(name: "gpt-4", cost: 4)]
        seed.record(.success(.models, attemptedAt: t0))
        seed.sparkline = [DailyCostPoint(day: t0, cost: 5)]
        seed.record(.success(.sparkline, attemptedAt: t0))
        api.enqueue(seed)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.metrics.sparkline.count, 1)

        // Next fetch: totals + models succeed, chart 429 with Retry-After.
        let retryAt = t0.addingTimeInterval(900)
        var partial = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 8, totalsRefreshedAt: t0)
        )
        partial.record(.success(.totals, attemptedAt: t0))
        partial.topModels = [ModelCost(name: "claude", cost: 7)]
        partial.record(.success(.models, attemptedAt: t0))
        partial.record(.failure(
            .sparkline,
            attemptedAt: t0,
            error: .rateLimited(retryAfter: retryAt),
            rateLimitedUntil: retryAt
        ))
        api.enqueue(partial)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 8 }
        await yieldBriefly()

        XCTAssertEqual(model.snapshot.todayCost, 8, "totals applied promptly")
        XCTAssertEqual(model.snapshot.metrics.topModels.first?.name, "claude", "models applied")
        XCTAssertEqual(model.snapshot.metrics.sparkline.count, 1, "previous chart preserved")
        XCTAssertEqual(model.metricsRateLimitedUntil, retryAt, "Retry-After honored")

        // The sparkline schedule must carry the authoritative pause.
        let schedule = model.scheduleStore.schedule(for: .sparkline, context: model.currentContext())
        XCTAssertEqual(schedule.nextEligibleAttempt, retryAt)
    }

    /// A totals 429 discards nothing and pauses the metrics bucket.
    func testTotals429KeepsSnapshotAndPauses() async {
        let model = makeModel()
        var seed = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 5, totalsRefreshedAt: t0)
        )
        seed.record(.success(.totals, attemptedAt: t0))
        api.enqueue(seed)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        let retryAt = t0.addingTimeInterval(600)
        var limited = SectionedFetchResult()
        limited.record(.failure(
            .totals,
            attemptedAt: t0,
            error: .rateLimited(retryAfter: retryAt),
            rateLimitedUntil: retryAt
        ))
        api.enqueue(limited)
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        XCTAssertEqual(model.snapshot.todayCost, 5)
        XCTAssertTrue(model.isStale)
        XCTAssertEqual(model.metricsRateLimitedUntil, retryAt)
    }

    /// Secondary responses finishing later must not hold back the primary cost
    /// display: totals apply as soon as the section pass resolves with values.
    func testTotalsApplyWhileSecondarySectionsFail() async {
        let model = makeModel()
        var result = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 12, totalsRefreshedAt: t0)
        )
        result.record(.success(.totals, attemptedAt: t0))
        result.record(.failure(.models, attemptedAt: t0, error: .httpStatus(500, nil)))
        result.record(.failure(.levels, attemptedAt: t0, error: .httpStatus(500, nil)))
        result.record(.failure(.sparkline, attemptedAt: t0, error: .httpStatus(500, nil)))
        api.enqueue(result)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        XCTAssertEqual(model.snapshot.todayCost, 12)
        XCTAssertFalse(model.isStale)
        // Failing sections got backoff, not an infinite deferral.
        let modelsSchedule = model.scheduleStore.schedule(for: .models, context: model.currentContext())
        XCTAssertEqual(modelsSchedule.consecutiveFailures, 1)
        XCTAssertGreaterThan(modelsSchedule.nextEligibleAttempt, t0)
    }

    /// A connection switch mid-flight can never apply the old connection's data.
    func testResultFromSupersededConnectionDoesNotApply() async throws {
        let model = makeModel()
        api.enqueueHang()
        model.refresh(forceBreakdown: true)
        await waitUntil { self.api.pendingHangCount >= 1 }

        // Switch credentials while A's request hangs.
        model.draftHost = "https://cloud.langfuse.com"
        model.draftPublicKey = "pk-test"
        model.draftSecretKey = "sk-other"
        var seed = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 3, totalsRefreshedAt: t0)
        )
        seed.record(.success(.totals, attemptedAt: t0))
        api.enqueue(seed)
        api.enqueueActivity(.fetched(nil))
        try model.saveSettings()
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 3)

        // A's late result resolves — must be dropped by generation + context.
        var stale = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 999, totalsRefreshedAt: t0)
        )
        stale.record(.success(.totals, attemptedAt: t0))
        api.resumeOldestHang(with: stale)
        await yieldBriefly()
        XCTAssertEqual(model.snapshot.todayCost, 3)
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
        for _ in 0..<8 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

// MARK: - Test doubles

private final class ControllableClock: AppClock, @unchecked Sendable {
    var instant: Date
    init(now: Date) { self.instant = now }
    func now() -> Date { instant }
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

private final class SectionedAPIClient: LangfuseAPIClienting, @unchecked Sendable {
    private let lock = NSLock()
    private enum Item {
        case value(SectionedFetchResult)
        case hang
    }

    private var queue: [Item] = []
    private var activityQueue: [Result<ActivityFetchResult, Error>] = []
    private var hangContinuations: [CheckedContinuation<SectionedFetchResult, Error>] = []
    private(set) var sectionCalls: [Set<MetricsQuerySection>] = []

    var pendingHangCount: Int {
        lock.lock(); defer { lock.unlock() }
        return hangContinuations.count
    }

    func enqueue(_ result: SectionedFetchResult) {
        lock.lock(); defer { lock.unlock() }
        queue.append(.value(result))
    }

    func enqueueHang() {
        lock.lock(); defer { lock.unlock() }
        queue.append(.hang)
    }

    func enqueueActivity(_ result: ActivityFetchResult) {
        lock.lock(); defer { lock.unlock() }
        activityQueue.append(.success(result))
    }

    func enqueueActivityError(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        activityQueue.append(.failure(error))
    }

    func resumeOldestHang(with result: SectionedFetchResult) {
        let cont: CheckedContinuation<SectionedFetchResult, Error>?
        lock.lock()
        cont = hangContinuations.isEmpty ? nil : hangContinuations.removeFirst()
        lock.unlock()
        cont?.resume(returning: result)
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
        case .hang:
            return try await withCheckedThrowingContinuation { cont in
                lock.withLock { hangContinuations.append(cont) }
            }
        }
    }

    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date,
        options: MetricsFetchOptions
    ) async throws -> DailyMetrics {
        DailyMetrics.empty
    }

    func fetchLatestActivity(host: String, publicKey: String, secretKey: String) async throws -> Date? {
        nil
    }

    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String,
        capabilities: CapabilityCache?,
        context: QueryContext?
    ) async throws -> ActivityFetchResult {
        let item: Result<ActivityFetchResult, Error>? = lock.withLock {
            activityQueue.isEmpty ? nil : activityQueue.removeFirst()
        }
        guard let item else { return .fetched(nil) }
        return try item.get()
    }
}
