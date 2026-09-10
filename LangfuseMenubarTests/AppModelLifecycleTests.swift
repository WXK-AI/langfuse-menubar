import XCTest
@testable import LangfuseMenubar

/// AppModel lifecycle: generation/cancellation, split 429 buckets, activity independence,
/// partial breakdown retry, timer / wake / midnight via injected clock + test seams.
@MainActor
final class AppModelLifecycleTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: ControllableClock!
    private var keychain: InMemoryKeychainStore!
    private var api: ControllableAPIClient!
    private var t0: Date!

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.appmodel.lifecycle.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        t0 = Date(timeIntervalSince1970: 1_700_000_000)
        clock = ControllableClock(now: t0)
        keychain = InMemoryKeychainStore()
        api = ControllableAPIClient()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        clock = nil
        keychain = nil
        api = nil
        t0 = nil
        super.tearDown()
    }

    // MARK: - 1. Generation / cancellation

    func testStaleRefreshResultDoesNotApplyAfterNewerRefresh() async {
        let model = makeConfiguredModel()

        api.enqueueMetricsHang()
        model.refresh(forceBreakdown: true)
        await waitUntil { self.api.pendingHangCount >= 1 }

        let newerCost: Double = 42
        api.enqueueMetrics(.success(Self.metrics(cost: newerCost, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(Date(timeIntervalSince1970: 99)))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        XCTAssertEqual(model.snapshot.todayCost, newerCost)
        XCTAssertEqual(model.status, .ok)

        // Stale in-flight A resolves after invalidation — must not overwrite newer snapshot.
        api.resumeOldestHang(
            with: .success(Self.metrics(cost: 999, now: t0.addingTimeInterval(-60), fullBreakdown: true))
        )
        await yieldBriefly()

        XCTAssertEqual(model.snapshot.todayCost, newerCost)
        XCTAssertEqual(model.status, .ok)
        XCTAssertFalse(model.isStale)
    }

    func testSaveSettingsInvalidatesInFlightRefresh() async throws {
        let model = makeConfiguredModel()

        api.enqueueMetricsHang()
        model.refresh(forceBreakdown: true)
        await waitUntil { self.api.pendingHangCount >= 1 }

        api.enqueueMetrics(.success(Self.metrics(cost: 7, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        // A credential change bumps the context revision and forces a refresh;
        // the in-flight pre-save result can never apply afterwards.
        model.draftDisplayName = "Prod"
        model.draftHost = "https://cloud.langfuse.com"
        model.draftPublicKey = "pk-test"
        model.draftSecretKey = "sk-test-2"
        try model.saveSettings()
        await waitUntil { model.status == .ok }

        XCTAssertEqual(model.snapshot.todayCost, 7)

        api.resumeOldestHang(with: .success(Self.metrics(cost: 111, now: t0, fullBreakdown: true)))
        await yieldBriefly()

        XCTAssertEqual(model.snapshot.todayCost, 7)
    }

    // MARK: - 2. Metrics success + activity failure

    func testActivityFailureDoesNotMarkMetricsStaleOrChangeStatus() async {
        let model = makeConfiguredModel()
        let priorActivity = Date(timeIntervalSince1970: 50)
        // Seed prior activity via a successful pair first.
        api.enqueueMetrics(.success(Self.metrics(cost: 1, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(priorActivity))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.lastActivityAt == priorActivity }

        api.enqueueMetrics(.success(Self.metrics(cost: 3.5, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.failure(AppError.httpStatus(500, "boom")))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 3.5 }
        await yieldBriefly()

        XCTAssertEqual(model.status, .ok)
        XCTAssertFalse(model.isStale)
        XCTAssertEqual(model.snapshot.lastActivityAt, priorActivity)
        XCTAssertNil(model.observationsRateLimitedUntil)
        XCTAssertNil(model.metricsRateLimitedUntil)
    }

    // MARK: - 3. Separate 429 buckets

    func testMetrics429PausesMetricsBucketOnly() async {
        let model = makeConfiguredModel()
        // Establish a good snapshot first so stale can be asserted.
        api.enqueueMetrics(.success(Self.metrics(cost: 2, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        let until = t0.addingTimeInterval(900)
        api.enqueueMetrics(.failure(AppError.rateLimited(retryAfter: until)))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        XCTAssertEqual(model.metricsRateLimitedUntil, until)
        XCTAssertNil(model.observationsRateLimitedUntil)
        XCTAssertTrue(model.isStale)
        XCTAssertEqual(model.snapshot.todayCost, 2)
        // Activity path was not started after metrics failure — bucket stays clear.
        XCTAssertEqual(model.status, .rateLimited(until: until))
    }

    func testActivity429PausesObservationsOnlyKeepsMetricsOK() async {
        let model = makeConfiguredModel()
        let until = t0.addingTimeInterval(600)
        api.enqueueMetrics(.success(Self.metrics(cost: 5, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.failure(AppError.rateLimited(retryAfter: until)))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok && model.observationsRateLimitedUntil != nil }

        XCTAssertEqual(model.status, .ok)
        XCTAssertFalse(model.isStale)
        XCTAssertEqual(model.snapshot.todayCost, 5)
        XCTAssertNil(model.metricsRateLimitedUntil)
        XCTAssertEqual(model.observationsRateLimitedUntil, until)
        XCTAssertTrue(model.isActivityRateLimited)
        XCTAssertEqual(model.rateLimitCaption, "Activity paused (rate limited)")
    }

    // MARK: - 4. Partial breakdown: per-section scheduling

    /// A failing section no longer holds back its siblings: after a models
    /// failure, the next automatic tick retries models (totals rides along on
    /// its own cadence) while the healthy levels section keeps its data and is
    /// not refetched until its full cadence elapses.
    func testPartialBreakdownPreservesFailedSectionAndRefetchesWhenDue() async throws {
        let model = makeConfiguredModel()
        let seedModelsAt = t0.addingTimeInterval(-3_600) // 1h ago

        // First full success establishes both section stamps.
        api.enqueueMetrics(.success(Self.metrics(
            cost: 1,
            now: seedModelsAt,
            fullBreakdown: true,
            modelsOK: true,
            levelsOK: true,
            topModels: [ModelCost(name: "gpt-4", cost: 1)]
        )))
        api.enqueueActivity(.success(nil))
        clock.instant = seedModelsAt
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.modelsRefreshedAt != nil }
        XCTAssertEqual(model.snapshot.modelsRefreshedAt, seedModelsAt)
        XCTAssertEqual(model.snapshot.levelsRefreshedAt, seedModelsAt)

        // Partial: models fail, levels OK — models stamp stays old, levels advances.
        let partialAt = try XCTUnwrap(t0)
        clock.instant = partialAt
        api.enqueueMetrics(.success(Self.metrics(
            cost: 2,
            now: partialAt,
            fullBreakdown: true,
            modelsOK: false,
            levelsOK: true,
            errorCount: 4
        )))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.todayCost == 2 }
        await yieldBriefly()

        XCTAssertEqual(model.snapshot.modelsRefreshedAt, seedModelsAt)
        XCTAssertEqual(model.snapshot.levelsRefreshedAt, partialAt)
        XCTAssertEqual(model.snapshot.metrics.errorCount, 4)
        XCTAssertEqual(model.snapshot.breakdownRefreshedAt, seedModelsAt)

        // Past the models backoff (~1–2 min) but inside the totals cadence, an
        // automatic tick retries the failed models section alone; levels is
        // still fresh for hours and is NOT requested.
        clock.instant = partialAt.addingTimeInterval(150)
        let callsBefore = api.metricsCallCount
        api.enqueueMetrics(.success(Self.metrics(
            cost: 3,
            now: clock.instant,
            fullBreakdown: true,
            modelsOK: true,
            levelsOK: true,
            topModels: [ModelCost(name: "gpt-4", cost: 2)]
        )))
        api.enqueueActivity(.success(nil))
        model.timerTickForTesting()
        await waitUntil { self.api.metricsCallCount > callsBefore }
        XCTAssertEqual(api.sectionCalls.last, [.models])
        let expectedModelsStamp = try XCTUnwrap(clock.instant)
        await waitUntil { model.snapshot.modelsRefreshedAt == expectedModelsStamp }
        XCTAssertEqual(model.snapshot.levelsRefreshedAt, partialAt, "healthy section not refetched")

        // After the full breakdown cadence (6h on the default conservative
        // budget), levels is due again too.
        clock.instant = partialAt.addingTimeInterval(6 * 3600 + 2)
        let callsBeforeDue = api.metricsCallCount
        api.enqueueMetrics(.success(Self.metrics(
            cost: 4,
            now: clock.instant,
            fullBreakdown: true,
            modelsOK: true,
            levelsOK: true,
            topModels: [ModelCost(name: "claude", cost: 4)]
        )))
        api.enqueueActivity(.success(nil))
        model.timerTickForTesting()
        await waitUntil { self.api.metricsCallCount > callsBeforeDue }
        XCTAssertTrue(api.sectionCalls.last?.contains(.levels) == true)
        XCTAssertTrue(api.sectionCalls.last?.contains(.sparkline) == true)
        await waitUntil { model.snapshot.todayCost == 4 }
        XCTAssertEqual(model.snapshot.levelsRefreshedAt, clock.instant)
    }

    // MARK: - 6. Timer tick

    func testTimerTickRunsRefreshWhenNotRateLimited() async {
        let model = makeConfiguredModel()
        api.enqueueMetrics(.success(Self.metrics(cost: 10, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))

        let before = api.metricsCallCount
        model.timerTickForTesting()
        await waitUntil { self.api.metricsCallCount > before }

        XCTAssertTrue(api.sectionCalls.last?.contains(.totals) == true)
        XCTAssertTrue(api.sectionCalls.last?.contains(.models) == true) // never fetched → due
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 10)
    }

    func testTimerTickSkippedWhileMetricsRateLimitedThenRunsAfterResume() async {
        let model = makeConfiguredModel()
        let until = t0.addingTimeInterval(900)

        // Seed OK then force metrics 429.
        api.enqueueMetrics(.success(Self.metrics(cost: 1, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        api.enqueueMetrics(.failure(AppError.rateLimited(retryAfter: until)))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        let callsAtPause = api.metricsCallCount
        clock.instant = t0.addingTimeInterval(60) // still before `until`
        model.timerTickForTesting()
        await yieldBriefly()
        XCTAssertEqual(api.metricsCallCount, callsAtPause, "timer must not refresh while metrics 429 active")

        clock.instant = until // resume boundary inclusive
        api.enqueueMetrics(.success(Self.metrics(cost: 8, now: until, fullBreakdown: false)))
        api.enqueueActivity(.success(nil))
        model.timerTickForTesting()
        await waitUntil { self.api.metricsCallCount > callsAtPause }
        await waitUntil { model.snapshot.todayCost == 8 }
        XCTAssertEqual(model.status, .ok)
        XCTAssertNil(model.metricsRateLimitedUntil)
    }

    // MARK: - 7. Wake

    func testWakeWithCredentialsSchedulesRefresh() async {
        let model = makeConfiguredModel()
        XCTAssertTrue(model.hasStoredCredentials)

        api.enqueueMetrics(.success(Self.metrics(cost: 12, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        let before = api.metricsCallCount
        model.handleWakeForTesting()
        await waitUntil { self.api.metricsCallCount > before }
        await waitUntil { model.status == .ok }
        XCTAssertEqual(model.snapshot.todayCost, 12)
        // Wake uses forceBreakdown: false; first-ever breakdown is still due.
        XCTAssertTrue(api.sectionCalls.last?.contains(.models) == true)
    }

    func testWakeWithoutCredentialsIsNoOp() async {
        let store = SettingsStore(defaults: defaults)
        let model = AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLoginController(status: .disabled),
            clock: clock
        )
        XCTAssertFalse(model.hasStoredCredentials)
        let before = api.metricsCallCount
        model.handleWakeForTesting()
        await yieldBriefly()
        XCTAssertEqual(api.metricsCallCount, before)
        XCTAssertEqual(model.status, .idle)
    }

    func testWakeSkippedWhileMetricsRateLimited() async {
        let model = makeConfiguredModel()
        let until = t0.addingTimeInterval(1_200)
        api.enqueueMetrics(.success(Self.metrics(cost: 1, now: t0, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.status == .ok }

        api.enqueueMetrics(.failure(AppError.rateLimited(retryAfter: until)))
        model.refresh(forceBreakdown: true)
        await waitUntil {
            if case .rateLimited = model.status { return true }
            return false
        }

        let before = api.metricsCallCount
        model.handleWakeForTesting()
        await yieldBriefly()
        XCTAssertEqual(api.metricsCallCount, before)
    }

    // MARK: - 8. Midnight

    func testNextMidnightFireDateIsLocalMidnightPlusDelay() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expectedMidnight = DateRangeCalculator.nextLocalMidnight(after: now)
        let fire = AppModel.nextMidnightFireDate(after: now)
        XCTAssertEqual(fire, expectedMidnight.addingTimeInterval(1))
        XCTAssertGreaterThan(fire, now)
    }

    func testMidnightHandlerForcesBreakdownRefresh() async throws {
        let model = makeConfiguredModel()
        // Establish recent breakdown so force=false would skip it; midnight must force.
        let recent = try XCTUnwrap(t0)
        api.enqueueMetrics(.success(Self.metrics(cost: 1, now: recent, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        model.refresh(forceBreakdown: true)
        await waitUntil { model.snapshot.breakdownRefreshedAt != nil }

        clock.instant = recent.addingTimeInterval(60)
        api.enqueueMetrics(.success(Self.metrics(cost: 99, now: clock.instant, fullBreakdown: true)))
        api.enqueueActivity(.success(nil))
        let before = api.metricsCallCount
        model.handleMidnightForTesting()
        await waitUntil { self.api.metricsCallCount > before }

        XCTAssertTrue(api.sectionCalls.last?.contains(.totals) == true)
        XCTAssertTrue(api.sectionCalls.last?.contains(.models) == true) // midnight forces breakdown
        await waitUntil { model.snapshot.todayCost == 99 }
    }

    func testMidnightHandlerNoOpWithoutCredentials() async {
        let store = SettingsStore(defaults: defaults)
        let model = AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLoginController(status: .disabled),
            clock: clock
        )
        let before = api.metricsCallCount
        model.handleMidnightForTesting()
        await yieldBriefly()
        XCTAssertEqual(api.metricsCallCount, before)
    }

    // MARK: - Helpers

    private func makeConfiguredModel() -> AppModel {
        let store = SettingsStore(defaults: defaults)
        var config = store.loadConnection()
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = "pk-test"
        config.displayName = "Test"
        store.saveConnection(config)
        store.hasCompletedOnboarding = true

        let secretAccount = KeychainAccount.secretKey(connectionId: config.id)
        try! keychain.setSecret(Data("sk-test".utf8), account: secretAccount)

        return AppModel(
            settings: store,
            keychain: keychain,
            api: api,
            launchAtLogin: FixedLaunchAtLoginController(status: .disabled),
            clock: clock
        )
    }

    private static func metrics(
        cost: Double,
        now: Date,
        fullBreakdown: Bool,
        modelsOK: Bool = true,
        levelsOK: Bool = true,
        topModels: [ModelCost] = [],
        errorCount: Double? = 0
    ) -> DailyMetrics {
        if fullBreakdown {
            return DailyMetrics(
                totalCost: cost,
                totalTokens: 100,
                observationCount: 10,
                avgLatencyMs: 50,
                p95LatencyMs: 80,
                errorCount: levelsOK ? errorCount : nil,
                topModels: modelsOK ? topModels : [],
                totalsRefreshedAt: now,
                modelsRefreshedAt: modelsOK ? now : nil,
                levelsRefreshedAt: levelsOK ? now : nil,
                modelsQuerySucceeded: modelsOK,
                levelsQuerySucceeded: levelsOK,
                sparklineQuerySucceeded: true
            )
        }
        return DailyMetrics(
            totalCost: cost,
            totalTokens: 100,
            observationCount: 10,
            avgLatencyMs: 50,
            p95LatencyMs: 80,
            errorCount: nil,
            topModels: [],
            totalsRefreshedAt: now,
            modelsRefreshedAt: nil,
            levelsRefreshedAt: nil,
            modelsQuerySucceeded: nil,
            levelsQuerySucceeded: nil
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
            try? await Task.sleep(nanoseconds: 5_000_000) // 5ms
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

    private enum MetricsItem {
        case value(Result<DailyMetrics, Error>)
        case hang
    }

    private var metricsQueue: [MetricsItem] = []
    private var activityQueue: [Result<Date?, Error>] = []
    private var hangContinuations: [CheckedContinuation<SectionedFetchResult, Error>] = []

    /// Recorded as requested section sets (new contract).
    private(set) var sectionCalls: [Set<MetricsQuerySection>] = []
    private(set) var activityCallCount = 0

    var metricsCallCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sectionCalls.count
    }

    var metricsCalls: [(options: MetricsFetchOptions, now: Date)] {
        lock.lock(); defer { lock.unlock() }
        return sectionCalls.map {
            (MetricsFetchOptions(includeBreakdown: $0.count > 1), Date())
        }
    }

    var pendingHangCount: Int {
        lock.lock(); defer { lock.unlock() }
        return hangContinuations.count
    }

    func enqueueMetrics(_ result: Result<DailyMetrics, Error>) {
        lock.lock(); defer { lock.unlock() }
        metricsQueue.append(.value(result))
    }

    func enqueueMetricsHang() {
        lock.lock(); defer { lock.unlock() }
        metricsQueue.append(.hang)
    }

    func enqueueActivity(_ result: Result<Date?, Error>) {
        lock.lock(); defer { lock.unlock() }
        activityQueue.append(result)
    }

    func resumeOldestHang(with result: Result<DailyMetrics, Error>) {
        let cont: CheckedContinuation<SectionedFetchResult, Error>?
        lock.lock()
        if hangContinuations.isEmpty {
            cont = nil
        } else {
            cont = hangContinuations.removeFirst()
        }
        lock.unlock()
        guard let cont else { return }
        switch result {
        case .success(let value):
            cont.resume(returning: Self.sectionsResult(from: value, now: Date()))
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }

    func testConnection(host: String, publicKey: String, secretKey: String) async throws {}

    /// Adapt a queued whole-pack result to the per-section contract:
    /// totals + every requested breakdown section share the queued value's
    /// success/failure, mirroring the old single-request behavior. Timestamps
    /// derive from the context (the model's injected clock), so scheduling and
    /// freshness stay consistent with the test's pinned time.
    private static func sectionsResult(
        from metrics: DailyMetrics,
        sections: Set<MetricsQuerySection> = Set(MetricsQuerySection.allCases),
        now: Date
    ) -> SectionedFetchResult {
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
        // A section whose query flag is false mirrors a failed request: the
        // outcome must be a failure so the scheduler applies backoff and the
        // snapshot keeps the previous section's data/stamp.
        if sections.contains(.models) {
            if metrics.modelsQuerySucceeded == true {
                result.topModels = metrics.topModels
                result.record(.success(.models, attemptedAt: now))
            } else {
                result.record(.failure(.models, attemptedAt: now, error: .httpStatus(500, nil)))
            }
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
                result.record(.success(.levels, attemptedAt: now))
            } else {
                result.record(.failure(.levels, attemptedAt: now, error: .httpStatus(500, nil)))
            }
        }
        if sections.contains(.sparkline) {
            if metrics.sparklineQuerySucceeded == true {
                result.sparkline = metrics.sparkline
                result.record(.success(.sparkline, attemptedAt: now))
            } else {
                result.record(.failure(.sparkline, attemptedAt: now, error: .httpStatus(500, nil)))
            }
        }
        return result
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
        let item: MetricsItem? = lock.withLock {
            sectionCalls.append(sections)
            if metricsQueue.isEmpty {
                return nil
            } else {
                return metricsQueue.removeFirst()
            }
        }

        let stamp = now
        guard let item else {
            return Self.sectionsResult(
                from: DailyMetrics(totalCost: 0, totalsRefreshedAt: stamp),
                sections: sections,
                now: stamp
            )
        }

        switch item {
        case .value(let result):
            switch result {
            case .success(let metrics):
                return Self.sectionsResult(from: metrics, sections: sections, now: stamp)
            case .failure(let error):
                throw error
            }
        case .hang:
            return try await withCheckedThrowingContinuation { cont in
                lock.withLock {
                    hangContinuations.append(cont)
                }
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
        let item: MetricsItem? = lock.withLock {
            if metricsQueue.isEmpty {
                return nil
            } else {
                return metricsQueue.removeFirst()
            }
        }

        guard let item else {
            return DailyMetrics(
                totalCost: 0,
                totalsRefreshedAt: now,
                modelsQuerySucceeded: options.includeBreakdown ? true : nil,
                levelsQuerySucceeded: options.includeBreakdown ? true : nil
            )
        }

        switch item {
        case .value(let result):
            return try result.get()
        case .hang:
            throw AppError.cancelled
        }
    }

    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
        let item: Result<Date?, Error>? = lock.withLock {
            activityCallCount += 1
            if activityQueue.isEmpty {
                return nil
            } else {
                return activityQueue.removeFirst()
            }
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
            activityCallCount += 1
            if activityQueue.isEmpty {
                return nil
            } else {
                return activityQueue.removeFirst()
            }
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
