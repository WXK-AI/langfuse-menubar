import XCTest
@testable import LangfuseMenubar

/// Connection/day isolation at the AppModel level: no section from a different
/// project/day may ever appear as current.
@MainActor
final class AppModelContextIsolationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: ControllableClock!
    private var keychain: InMemoryKeychainStore!
    private var api: SectionedAPIClient!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.context.\(UUID().uuidString)"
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

    private func makeModel(publicKey: String = "pk-a") -> AppModel {
        let store = SettingsStore(defaults: defaults)
        var config = store.loadConnection()
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = publicKey
        store.saveConnection(config)
        store.hasCompletedOnboarding = true
        try! keychain.setSecret(
            Data("sk-a".utf8),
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

    private func fullResult(cost: Double, at date: Date) -> SectionedFetchResult {
        var result = SectionedFetchResult(
            totals: DailyMetrics(totalCost: cost, totalsRefreshedAt: date)
        )
        result.record(.success(.totals, attemptedAt: date))
        result.topModels = [ModelCost(name: "gpt-4", cost: cost)]
        result.record(.success(.models, attemptedAt: date))
        result.health = HealthSample(
            errorCount: 2,
            totalObservations: 10,
            windowStart: date,
            windowEnd: date.addingTimeInterval(86_400),
            sampledAt: date
        )
        result.record(.success(.levels, attemptedAt: date))
        result.sparkline = [DailyCostPoint(day: date, cost: cost)]
        result.record(.success(.sparkline, attemptedAt: date))
        return result
    }

    /// A → B with a failed totals fetch: nothing from A may show under B.
    func testConnectionSwitchWithFailedTotalsShowsNothingFromA() async throws {
        let model = makeModel()
        api.enqueue(fullResult(cost: 42, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 42)
        XCTAssertFalse(model.snapshot.metrics.topModels.isEmpty)

        // Switch to project B; B's first fetch fails entirely.
        model.draftHost = "https://cloud.langfuse.com"
        model.draftPublicKey = "pk-b"
        model.draftSecretKey = "sk-b"
        api.enqueueFailure(AppError.offline)
        try model.saveSettings()
        await waitUntil { model.status == .offline }

        XCTAssertNil(model.snapshot.todayCost, "A's totals must not show under B")
        XCTAssertTrue(model.snapshot.metrics.topModels.isEmpty, "A's models must not show under B")
        XCTAssertNil(model.snapshot.metrics.health, "A's health must not show under B")
        XCTAssertEqual(model.snapshot.refreshedAt, .distantPast)
        XCTAssertFalse(model.isStale, "nothing to be stale about for the new connection")
    }

    /// A → B with partial success: B's totals arrive but B's models query fails;
    /// B must NOT inherit A's model list.
    func testConnectionSwitchWithPartialSuccessDoesNotInheritSecondaryData() async throws {
        let model = makeModel()
        api.enqueue(fullResult(cost: 10, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.metrics.topModels.first?.name, "gpt-4")

        model.draftHost = "https://cloud.langfuse.com"
        model.draftPublicKey = "pk-b"
        model.draftSecretKey = "sk-b"
        var bPartial = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 7, totalsRefreshedAt: t0)
        )
        bPartial.record(.success(.totals, attemptedAt: t0))
        bPartial.record(.failure(.models, attemptedAt: t0, error: .httpStatus(500, nil)))
        bPartial.record(.failure(.levels, attemptedAt: t0, error: .httpStatus(500, nil)))
        bPartial.record(.failure(.sparkline, attemptedAt: t0, error: .httpStatus(500, nil)))
        api.enqueue(bPartial)
        api.enqueueActivity(.fetched(nil))
        try model.saveSettings()
        await waitUntil { model.status == .ok }

        XCTAssertEqual(model.snapshot.todayCost, 7)
        XCTAssertTrue(model.snapshot.metrics.topModels.isEmpty, "B failed models; A's list must not linger")
        XCTAssertNil(model.snapshot.metrics.health, "B failed levels; A's health must not linger")
        XCTAssertTrue(model.snapshot.metrics.sparkline.isEmpty, "B failed chart; A's chart must not linger")
    }

    /// Midnight with a failed levels fetch: yesterday's health must not appear
    /// under today's totals.
    func testMidnightWithFailedLevelsDoesNotShowYesterdayHealth() async {
        let model = makeModel()
        api.enqueue(fullResult(cost: 20, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertNotNil(model.snapshot.metrics.health)

        // Roll past local midnight; the new day's fetch succeeds totals but
        // fails levels.
        clock.instant = t0.addingTimeInterval(86_400 + 5)
        var newDay = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 1, totalsRefreshedAt: clock.instant)
        )
        newDay.record(.success(.totals, attemptedAt: clock.instant))
        newDay.record(.failure(.levels, attemptedAt: clock.instant, error: .httpStatus(500, nil)))
        newDay.record(.failure(.models, attemptedAt: clock.instant, error: .httpStatus(500, nil)))
        newDay.record(.failure(.sparkline, attemptedAt: clock.instant, error: .httpStatus(500, nil)))
        api.enqueue(newDay)
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        XCTAssertEqual(model.snapshot.todayCost, 1)
        XCTAssertNil(model.snapshot.metrics.health, "yesterday's errors must not show under today")
        XCTAssertNil(model.snapshot.metrics.errorCount)
        XCTAssertTrue(model.snapshot.metrics.sparkline.isEmpty)
    }

    /// Midnight while offline: the display resets for the new day rather than
    /// parading yesterday's data as current.
    func testMidnightOfflineDoesNotPassYesterdayOffAsToday() async {
        let model = makeModel()
        api.enqueue(fullResult(cost: 33, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        clock.instant = t0.addingTimeInterval(86_400 + 5)
        api.enqueueFailure(AppError.offline)
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .offline }

        XCTAssertNil(model.snapshot.todayCost, "offline at midnight: yesterday's cost is not today's")
        XCTAssertTrue(model.snapshot.metrics.topModels.isEmpty)
    }

    /// A timezone change re-scopes the context; old-zone data is not merged.
    func testTimezoneChangeDoesNotMixData() async throws {
        let model = makeModel()
        api.enqueue(fullResult(cost: 11, at: t0))
        api.enqueueActivity(.fetched(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 11)

        // Simulate the zone change by rebuilding a context under a different
        // calendar and verifying compatibility directly (the AppModel reads the
        // system calendar; the context contract is what protects the merge).
        let oldContext = model.currentContext()
        var otherZone = Calendar(identifier: .gregorian)
        otherZone.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let newContext = QueryContext(
            connection: model.connection,
            credentialRevision: 0,
            now: clock.now(),
            calendar: otherZone
        )
        if oldContext.timeZoneIdentifier != newContext.timeZoneIdentifier {
            XCTAssertFalse(oldContext.isCompatible(with: newContext))
        }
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
    private var queue: [Result<SectionedFetchResult, Error>] = []
    private var activityQueue: [ActivityFetchResult] = []
    private(set) var sectionCalls: [Set<MetricsQuerySection>] = []

    func enqueue(_ result: SectionedFetchResult) {
        lock.lock(); defer { lock.unlock() }
        queue.append(.success(result))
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
        let item: Result<SectionedFetchResult, Error>? = lock.withLock {
            sectionCalls.append(sections)
            return queue.isEmpty ? nil : queue.removeFirst()
        }
        guard let item else { return SectionedFetchResult() }
        return try item.get()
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
        let item: ActivityFetchResult? = lock.withLock {
            activityQueue.isEmpty ? nil : activityQueue.removeFirst()
        }
        return item ?? .fetched(nil)
    }
}
