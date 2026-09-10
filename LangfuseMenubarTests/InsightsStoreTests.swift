import XCTest
@testable import LangfuseMenubar

/// Storage-layer correctness: schema versioning and migrations (v1 → v2),
/// normalized account keys, bucket upsert/replace semantics, cascading
/// deletion, event deduplication, import atomicity, tri-state quota patches,
/// retention, reload identity, and the privacy audit.
final class InsightsStoreTests: XCTestCase {
    private var fileURL: URL!
    private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("insights-store-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("store.sqlite")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        super.tearDown()
    }

    private func makeStore() throws -> InsightsStore {
        try InsightsStore.open(url: fileURL)
    }

    private func makeMeasure(value: Double?, coverage: CoverageState = .complete) -> UsageMeasure {
        UsageMeasure(
            value: value,
            unit: .tokens,
            basis: .reported,
            coverage: coverage,
            sourceId: "src",
            harnessId: nil,
            providerId: nil,
            accountId: nil,
            scopeStart: t0,
            scopeEnd: t0.addingTimeInterval(86_400),
            bucketTimeZoneIdentifier: "UTC",
            observedAt: t0
        )
    }

    private func makeBucket(
        sourceId: String = "src",
        accountId: String?,
        day: String,
        tokens: Double,
        revision: Int = 1
    ) -> ProviderDayBucket {
        ProviderDayBucket(
            sourceId: sourceId,
            accountId: accountId,
            day: day,
            bucketStart: t0,
            bucketEnd: t0.addingTimeInterval(86_400),
            bucketTimeZone: "UTC",
            metrics: [.totalTokens: makeMeasure(value: tokens)],
            revision: revision
        )
    }

    // MARK: - Schema version / reopen

    /// A fresh store migrates to the current version; the version is observed
    /// through a reopen (userVersion must read its PRAGMA row, not a stale
    /// post-DONE column read).
    func testFreshStoreMigratesToCurrentVersionAndSurvivesReopen() async throws {
        let store = try makeStore()
        let reopened = try makeStore()
        let sources = try await reopened.sources()
        XCTAssertEqual(sources.count, 0)
        // The store opens without the "newer than build" error — the version
        // check reads the persisted version, not zero.
        _ = try await reopened.eventCount()
        _ = try await store.eventCount()
    }

    /// A store written by a later build (higher user_version) is rejected,
    /// not downgraded.
    func testNewerSchemaVersionIsRejected() async throws {
        _ = try makeStore() // create + migrate
        // Manually push the version past what this build supports.
        let db = try SQLiteDatabase(path: fileURL.path)
        try db.setUserVersion(InsightsMigration.currentVersion + 5)
        XCTAssertThrowsError(try InsightsStore(database: db)) { error in
            guard case SQLiteDatabase.SQLiteError.stepFailed(_, let operation) = error else {
                return XCTFail("Expected stepFailed with version message, got \(error)")
            }
            XCTAssertTrue(operation.contains("newer than this build supports"))
        }
    }

    /// Version and counts survive a file-backed reopen.
    func testCountsSurviveReopen() async throws {
        let store = try makeStore()
        try await store.upsertDayBucket(makeBucket(accountId: nil, day: "2026-09-01", tokens: 100), now: t0)
        try await store.insertEvents([
            InsightsStore.NormalizedEvent(
                sourceId: "src", nativeId: "e1", accountId: nil, sessionId: nil,
                occurredAt: t0, metricKey: .requests, value: 1, unit: .requests, basis: .observed
            )
        ], recordedAt: t0)

        let reopened = try makeStore()
        let buckets = try await reopened.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-01", toDay: "2026-09-30")
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 100)
        let h1 = try await reopened.eventCount()
        XCTAssertEqual(h1, 1, "event count must be readable after reopen")
        let h2 = try await reopened.bucketCount()
        XCTAssertEqual(h2, 1, "bucket count must be readable after reopen")
    }

    // MARK: - v1 → v2 migration

    /// Build a genuine v1 database by hand (nullable account_id composite
    /// keys), then open it through InsightsStore: migration to v2 preserves
    /// data and enforces uniqueness for nil-account buckets.
    func testMigrationFromV1PreservesDataAndEnforcesNilAccountUniqueness() async throws {
        let db = try SQLiteDatabase(path: fileURL.path)
        try createV1Schema(db)
        try db.setUserVersion(1)
        // v1 rows: one nil-account bucket (two rows — v1 allowed duplicates
        // because NULL keys are distinct in SQLite), one with an account.
        try db.execute("""
        INSERT INTO day_buckets (source_id, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        VALUES ('src', NULL, '2026-09-01', 0, 86400, 'UTC', 1, 0)
        """)
        try db.execute("""
        INSERT INTO day_buckets (source_id, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        VALUES ('src', NULL, '2026-09-01', 0, 86400, 'UTC', 1, 0)
        """)
        try db.execute("""
        INSERT INTO day_buckets (source_id, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        VALUES ('src', 'acc-1', '2026-09-01', 0, 86400, 'UTC', 1, 0)
        """)
        try db.execute("""
        INSERT INTO bucket_metrics (source_id, account_id, day, metric_key, value, unit, basis, coverage, observed_at)
        VALUES ('src', 'acc-1', '2026-09-01', 'totalTokens', 500, 'tokens', 'reported', 'complete', 0)
        """)
        try db.execute("""
        INSERT INTO quota_accounts (bucket_scope_key, account_id, provider_id, bucket_scope_id, display_name, plan_name,
            observing_source_id, state, origin, observed_at, stale_after, updated_at)
        VALUES ('p|a|b', 'a', 'p', 'b', 'Acc', NULL, 'src', 'available', 'poll', 100, NULL, 100)
        """)
        try db.execute("""
        INSERT INTO quota_windows (bucket_scope_key, window_id, label, duration_minutes, used_percent, used_native, limit_native, reset_at, last_observed_field_at)
        VALUES ('p|a|b', 'w1', 'Five hour', 300, 40.0, 4, 10, 200, NULL)
        """)

        // Opening migrates v1 → v2.
        let store = try InsightsStore(database: db)

        // Data preserved: account-bearing bucket with metrics, quota state.
        let buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-01", toDay: "2026-09-30")
        XCTAssertEqual(buckets.count, 2, "both the nil-account and account-bearing buckets survive")
        let accountBucket = try XCTUnwrap(buckets.first { $0.accountId == "acc-1" })
        XCTAssertEqual(accountBucket.metrics[.totalTokens]?.value, 500)
        let nilBucket = try XCTUnwrap(buckets.first { $0.accountId == nil })
        XCTAssertNotNil(nilBucket)

        let quotas = try await store.quotaAccounts(now: t0)
        XCTAssertEqual(quotas.count, 1)
        XCTAssertEqual(quotas[0].windows.first?.usedPercent, 40.0)

        // Uniqueness now enforced: a second nil-account bucket for the same
        // day replaces rather than duplicates (the v1 table allowed both to
        // coexist, silently double-counting).
        let before = try await store.bucketCount()
        try await store.upsertDayBucket(makeBucket(accountId: nil, day: "2026-09-01", tokens: 42, revision: 2), now: t0)
        let h3 = try await store.bucketCount()
        XCTAssertEqual(h3, before, "nil-account upsert replaces, never duplicates")
        let after = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-01", toDay: "2026-09-30")
        let nilBuckets = after.filter { $0.accountId == nil && $0.day == "2026-09-01" }
        XCTAssertEqual(nilBuckets.count, 1, "exactly one nil-account bucket for the day after upsert")
        XCTAssertEqual(nilBuckets[0].metrics[.totalTokens]?.value, 42)
    }

    /// The v2 composite primary key physically rejects duplicate
    /// (source, account, day) rows at the database level.
    func testNilAccountUniquenessEnforcedBySchema() async throws {
        let store = try makeStore()
        try await store.upsertDayBucket(makeBucket(accountId: nil, day: "2026-09-01", tokens: 10), now: t0)
        try await store.upsertDayBucket(makeBucket(accountId: nil, day: "2026-09-01", tokens: 20, revision: 1), now: t0)
        // Same revision: rejected as stale → no change.
        let buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-01", toDay: "2026-09-01")
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 10)

        // Raw duplicate insert violates the PK (normalized account_key).
        let db = try SQLiteDatabase(path: fileURL.path)
        XCTAssertThrowsError(try db.execute("""
        INSERT INTO day_buckets (source_id, account_key, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        VALUES ('src', '', NULL, '2026-09-01', 0, 86400, 'UTC', 1, 0)
        """), "the normalized account_key primary key must reject duplicates")
    }

    // MARK: - Bucket revision semantics

    /// Same-or-newer stored revision → no-op; newer incoming revision →
    /// replace (cumulative totals never append).
    func testBucketRevisionReplaceSemantics() async throws {
        let store = try makeStore()
        try await store.upsertDayBucket(makeBucket(accountId: "a", day: "2026-09-02", tokens: 100, revision: 2), now: t0)

        // Same revision: no-op.
        var written = try await store.upsertDayBucket(makeBucket(accountId: "a", day: "2026-09-02", tokens: 500, revision: 2), now: t0)
        XCTAssertFalse(written)
        var buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-02", toDay: "2026-09-02")
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 100)

        // Older revision: no-op.
        written = try await store.upsertDayBucket(makeBucket(accountId: "a", day: "2026-09-02", tokens: 999, revision: 1), now: t0)
        XCTAssertFalse(written)
        buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-02", toDay: "2026-09-02")
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 100)

        // Newer revision: full replacement, no stale metric rows linger.
        try await store.upsertDayBucket(
            makeBucket(accountId: "a", day: "2026-09-02", tokens: 300, revision: 5),
            now: t0
        )
        // Also carry a second metric to prove replacement removes old rows.
        var richer = makeBucket(accountId: "a", day: "2026-09-02", tokens: 300, revision: 5)
        richer.metrics[.requests] = makeMeasure(value: 7)
        richer.revision = 6
        try await store.upsertDayBucket(richer, now: t0)
        buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-02", toDay: "2026-09-02")
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 300)
        XCTAssertEqual(buckets[0].metrics[.requests]?.value, 7)
        let h4 = try await store.bucketCount()
        XCTAssertEqual(h4, 1)
    }

    // MARK: - Cascading deletion

    /// bucket_metrics cascade via FK when a bucket row is deleted; the store's
    /// connection-scoped deletion removes everything a source produced.
    func testCascadingDeletion() async throws {
        let store = try makeStore()
        try await store.upsertDayBucket(makeBucket(accountId: "a", day: "2026-09-03", tokens: 10), now: t0)
        try await store.insertEvents([
            InsightsStore.NormalizedEvent(
                sourceId: "src", nativeId: "e1", accountId: "a", sessionId: "s1",
                occurredAt: t0, metricKey: .totalTokens, value: 10, unit: .tokens, basis: .observed
            )
        ], recordedAt: t0)
        try await store.recordCheckpoint(
            InsightsStore.ImportCheckpoint(
                sourceId: "src", importerId: "imp", fileIdentity: "f1",
                byteOffset: 100, lineOffset: 3, lastEventNativeId: "e1"
            ),
            now: t0
        )
        try await store.applyQuotaPatch(makeQuotaPatch(state: .available))
        try await store.upsertSource(makeRegistration(), now: t0)

        let h5 = try await store.eventCount()
        XCTAssertEqual(h5, 1)
        let h6 = try await store.bucketCount()
        XCTAssertEqual(h6, 1)

        try await store.deleteAllData(sourceId: "src")
        let h7 = try await store.eventCount()
        XCTAssertEqual(h7, 0)
        let h8 = try await store.bucketCount()
        XCTAssertEqual(h8, 0)
        let h9 = try await store.sourceCount()
        XCTAssertEqual(h9, 0)
        let n1 = try await store.checkpoint(sourceId: "src", importerId: "imp", fileIdentity: "f1")
        XCTAssertNil(n1)
        let h10 = try await store.quotaAccounts(now: t0).count
        XCTAssertEqual(h10, 0, "quota observed by the deleted source goes too")

        // The FK cascade itself: metrics rows die with their bucket row.
        try await store.upsertSource(makeRegistration(), now: t0)
        try await store.upsertDayBucket(makeBucket(accountId: "b", day: "2026-09-04", tokens: 5), now: t0)
        let db = try SQLiteDatabase(path: fileURL.path)
        try db.execute("DELETE FROM day_buckets")
        let metrics = try db.prepare("SELECT COUNT(*) FROM bucket_metrics", operation: "countMetrics")
        if try metrics.stepOnce() {
            XCTAssertEqual(metrics.int(0), 0, "bucket_metrics cascade with their bucket rows")
        }
    }

    // MARK: - Event deduplication and retention

    func testDuplicateEventsAreIgnored() async throws {
        let store = try makeStore()
        let events = (1...5).map { i in
            InsightsStore.NormalizedEvent(
                sourceId: "src", nativeId: "e\(i)", accountId: nil, sessionId: "s1",
                occurredAt: t0, metricKey: .totalTokens, value: 1, unit: .tokens, basis: .observed
            )
        }
        let first = try await store.insertEvents(events, recordedAt: t0)
        XCTAssertEqual(first, 5)
        // Replay the same batch: zero new rows.
        let second = try await store.insertEvents(events, recordedAt: t0)
        XCTAssertEqual(second, 0)
        let h11 = try await store.eventCount()
        XCTAssertEqual(h11, 5)

        // Same file imported twice end-to-end via importBatch.
        let third = try await store.importBatch(
            buckets: [],
            events: events,
            checkpoint: InsightsStore.ImportCheckpoint(
                sourceId: "src", importerId: "imp", fileIdentity: "f1",
                byteOffset: 500, lineOffset: 5, lastEventNativeId: "e5"
            ),
            now: t0
        )
        XCTAssertEqual(third, 0, "reimport of identical events inserts nothing")
        let h12 = try await store.eventCount()
        XCTAssertEqual(h12, 5)
        let n2 = try await store.checkpoint(sourceId: "src", importerId: "imp", fileIdentity: "f1")
        XCTAssertEqual(n2?.byteOffset, 500)
    }

    /// Pruning removes old events; the checkpoint survives; reimporting the
    /// same content after pruning restores the original count (not double).
    func testPruneThenReimportDoesNotDoubleCount() async throws {
        let store = try makeStore()
        let events = (1...5).map { i in
            InsightsStore.NormalizedEvent(
                sourceId: "src", nativeId: "e\(i)", accountId: nil, sessionId: nil,
                occurredAt: t0, metricKey: .totalTokens, value: 1, unit: .tokens, basis: .observed
            )
        }
        _ = try await store.importBatch(
            buckets: [makeBucket(accountId: nil, day: "2026-09-05", tokens: 5)],
            events: events,
            checkpoint: InsightsStore.ImportCheckpoint(
                sourceId: "src", importerId: "imp", fileIdentity: "f1",
                byteOffset: 500, lineOffset: 5, lastEventNativeId: "e5"
            ),
            now: t0
        )
        let h13 = try await store.eventCount()
        XCTAssertEqual(h13, 5)

        let pruned = try await store.pruneEvents(olderThan: t0.addingTimeInterval(60))
        XCTAssertEqual(pruned, 5)
        let h14 = try await store.eventCount()
        XCTAssertEqual(h14, 0)
        let h15 = try await store.checkpoint(sourceId: "src", importerId: "imp", fileIdentity: "f1")
        XCTAssertEqual(h15?.byteOffset, 500, "checkpoints survive pruning")

        // Full reimport (no checkpoint honored): 5 events again, not 10; the
        // bucket upsert is revision-idempotent too.
        _ = try await store.importBatch(
            buckets: [makeBucket(accountId: nil, day: "2026-09-05", tokens: 5)],
            events: events,
            checkpoint: nil,
            now: t0
        )
        let h15b = try await store.eventCount()
        XCTAssertEqual(h15b, 5, "pruned history reimports once, not twice")
        let h16 = try await store.bucketCount()
        XCTAssertEqual(h16, 1)
        let buckets = try await store.dayBuckets(sourceIds: ["src"], fromDay: "2026-09-05", toDay: "2026-09-05")
        XCTAssertEqual(buckets[0].metrics[.totalTokens]?.value, 5, "bucket value not doubled")
    }

    // MARK: - Atomic import

    /// A failing statement inside importBatch (forced via a trigger on a
    /// second connection, standing in for disk failure/interruption) rolls
    /// back the whole batch: no events, no buckets, no checkpoint.
    func testImportBatchIsAtomic() async throws {
        let store = try makeStore()
        // Install a failing trigger through a second connection (WAL allows
        // this while the store holds its own handle).
        let db = try SQLiteDatabase(path: fileURL.path)
        try db.execute("""
        CREATE TRIGGER fail_on_event BEFORE INSERT ON events
        BEGIN SELECT RAISE(ABORT, 'forced'); END
        """)

        let events = [
            InsightsStore.NormalizedEvent(
                sourceId: "src", nativeId: "e1", accountId: nil, sessionId: nil,
                occurredAt: t0, metricKey: .totalTokens, value: 1, unit: .tokens, basis: .observed
            )
        ]
        do {
            _ = try await store.importBatch(
                buckets: [makeBucket(accountId: nil, day: "2026-09-06", tokens: 10)],
                events: events,
                checkpoint: InsightsStore.ImportCheckpoint(
                    sourceId: "src", importerId: "imp", fileIdentity: "f1",
                    byteOffset: 10, lineOffset: 1, lastEventNativeId: "e1"
                ),
                now: t0
            )
            XCTFail("importBatch must throw when a statement fails mid-transaction")
        } catch {
            // expected: the forced trigger aborts the insert
        }

        // Nothing committed: buckets, events, and the checkpoint all absent.
        let h17 = try await store.eventCount()
        XCTAssertEqual(h17, 0)
        let h18 = try await store.bucketCount()
        XCTAssertEqual(h18, 0)
        let n3 = try await store.checkpoint(sourceId: "src", importerId: "imp", fileIdentity: "f1")
        XCTAssertNil(n3)

        // Removing the trigger lets the identical batch commit in full.
        try db.execute("DROP TRIGGER fail_on_event")
        _ = try await store.importBatch(
            buckets: [makeBucket(accountId: nil, day: "2026-09-06", tokens: 10)],
            events: events,
            checkpoint: InsightsStore.ImportCheckpoint(
                sourceId: "src", importerId: "imp", fileIdentity: "f1",
                byteOffset: 10, lineOffset: 1, lastEventNativeId: "e1"
            ),
            now: t0
        )
        let h19 = try await store.eventCount()
        XCTAssertEqual(h19, 1)
        let h20 = try await store.bucketCount()
        XCTAssertEqual(h20, 1)
        let n4 = try await store.checkpoint(sourceId: "src", importerId: "imp", fileIdentity: "f1")
        XCTAssertEqual(n4?.byteOffset, 10)
    }

    // MARK: - Quota tri-state patches

    private func makeQuotaPatch(state: QuotaState = .available) -> QuotaAccountPatch {
        QuotaAccountPatch(
            account: AccountIdentity(
                id: "acc-1", providerId: "openai",
                displayName: "ChatGPT Plus", planName: "Plus"
            ),
            bucketScopeId: "primary",
            observingSourceId: "src",
            state: state,
            origin: .poll,
            observedAt: t0,
            staleAfter: t0.addingTimeInterval(3_600),
            windows: [
                QuotaWindowPatch(
                    id: "five_hour",
                    label: "Five hour",
                    durationMinutes: .set(300),
                    usedPercent: .set(40.0),
                    usedNative: .set(4),
                    limitNative: .set(10),
                    resetAt: .set(t0.addingTimeInterval(1_800)),
                    observedAt: t0
                )
            ]
        )
    }

    /// Absent preserves, explicit .clear erases, .set replaces — per field,
    /// with per-field observation timestamps persisted and restored.
    func testQuotaPatchTriStateSemantics() async throws {
        let store = try makeStore()
        try await store.applyQuotaPatch(makeQuotaPatch())

        var accounts0 = try await store.quotaAccounts(now: t0)
        var state = try XCTUnwrap(accounts0.first)
        var window = try XCTUnwrap(state.windows.first { $0.id == "five_hour" })
        XCTAssertEqual(window.usedPercent, 40.0)
        XCTAssertEqual(window.usedNative, 4)
        XCTAssertEqual(window.limitNative, 10)
        XCTAssertEqual(window.durationMinutes, 300)
        XCTAssertEqual(window.lastObservedFieldAt["usedPercent"], t0)
        XCTAssertEqual(window.lastObservedFieldAt["limitNative"], t0)

        // Sparse patch: only usedPercent carried (.set); everything else absent.
        let later = t0.addingTimeInterval(600)
        try await store.applyQuotaPatch(QuotaAccountPatch(
            account: state.account,
            bucketScopeId: state.bucketScopeId,
            observingSourceId: "src",
            state: .available,
            origin: .poll,
            observedAt: later,
            staleAfter: later.addingTimeInterval(3_600),
            windows: [
                QuotaWindowPatch(
                    id: "five_hour",
                    label: nil,
                    durationMinutes: .absent,
                    usedPercent: .set(85.5),
                    usedNative: .absent,
                    limitNative: .absent,
                    resetAt: .absent,
                    observedAt: later
                )
            ]
        ))
        var accountsLater = try await store.quotaAccounts(now: later)
        state = try XCTUnwrap(accountsLater.first)
        window = try XCTUnwrap(state.windows.first { $0.id == "five_hour" })
        XCTAssertEqual(window.usedPercent, 85.5, "carried field replaces")
        XCTAssertEqual(window.usedNative, 4, "absent field preserves")
        XCTAssertEqual(window.limitNative, 10, "absent field preserves")
        XCTAssertEqual(window.durationMinutes, 300, "absent field preserves")
        XCTAssertEqual(window.lastObservedFieldAt["usedPercent"], later, "replaced field restamps")
        XCTAssertEqual(window.lastObservedFieldAt["limitNative"], t0, "preserved field keeps its stamp")

        // Explicit .clear: the provider asserted the value is now unknown.
        let clearAt = later.addingTimeInterval(300)
        try await store.applyQuotaPatch(QuotaAccountPatch(
            account: state.account,
            bucketScopeId: state.bucketScopeId,
            observingSourceId: "src",
            state: .available,
            origin: .poll,
            observedAt: clearAt,
            staleAfter: clearAt.addingTimeInterval(3_600),
            windows: [
                QuotaWindowPatch(
                    id: "five_hour",
                    label: nil,
                    durationMinutes: .absent,
                    usedPercent: .clear,
                    usedNative: .absent,
                    limitNative: .absent,
                    resetAt: .clear,
                    observedAt: clearAt
                )
            ]
        ))
        var accountsClear = try await store.quotaAccounts(now: clearAt)
        state = try XCTUnwrap(accountsClear.first)
        window = try XCTUnwrap(state.windows.first { $0.id == "five_hour" })
        XCTAssertNil(window.usedPercent, "explicit clear erases")
        XCTAssertNil(window.resetAt, "explicit clear erases")
        XCTAssertEqual(window.usedNative, 4, "untouched field survives the clear of others")
        XCTAssertEqual(window.lastObservedFieldAt["usedPercent"], clearAt)

        // Everything survives a reopen, including per-field timestamps.
        let reopened = try makeStore()
        var reopenedAccounts = try await reopened.quotaAccounts(now: clearAt)
        let reopenedState = try XCTUnwrap(reopenedAccounts.first)
        let reopenedWindow = try XCTUnwrap(reopenedState.windows.first { $0.id == "five_hour" })
        XCTAssertNil(reopenedWindow.usedPercent)
        XCTAssertEqual(reopenedWindow.usedNative, 4)
        XCTAssertEqual(reopenedWindow.lastObservedFieldAt["usedPercent"], clearAt)
        XCTAssertEqual(reopenedWindow.lastObservedFieldAt["limitNative"], t0)
    }

    /// An account whose staleAfter passed without a fresh observation reads
    /// as stale — never as zero usage.
    func testPastStaleAfterReportsStaleNotZero() async throws {
        let store = try makeStore()
        try await store.applyQuotaPatch(makeQuotaPatch())
        let afterStale = t0.addingTimeInterval(3_601)
        let accountsStale = try await store.quotaAccounts(now: afterStale)
        let state = try XCTUnwrap(accountsStale.first)
        XCTAssertEqual(state.state, .stale)
        // The last observed values remain; they are not zeroed.
        XCTAssertEqual(state.windows.first?.usedPercent, 40.0)
    }

    /// usedPercent above 100 is preserved in storage (the UI clamps only the bar).
    func testUsedPercentAbove100IsPreserved() async throws {
        let store = try makeStore()
        try await store.applyQuotaPatch(QuotaAccountPatch(
            account: AccountIdentity(id: "a", providerId: "p", displayName: "A", planName: nil),
            bucketScopeId: "primary",
            observingSourceId: "src",
            state: .available,
            origin: .push,
            observedAt: t0,
            staleAfter: t0.addingTimeInterval(600),
            windows: [
                QuotaWindowPatch(
                    id: "w", label: "Weekly",
                    durationMinutes: .absent, usedPercent: .set(143.2),
                    usedNative: .absent, limitNative: .absent,
                    resetAt: .absent, observedAt: t0
                )
            ]
        ))
        let accountsPct = try await store.quotaAccounts(now: t0)
        let state = try XCTUnwrap(accountsPct.first)
        XCTAssertEqual(state.windows.first?.usedPercent, 143.2)
    }

    // MARK: - Identity across reloads

    func testFullIdentitySurvivesReload() async throws {
        let store = try makeStore()
        let registration = SourceRegistration(
            sourceId: "src",
            displayName: "Codex · Work",
            harness: HarnessIdentity.codex,
            provider: ProviderIdentity.openai,
            account: AccountIdentity(
                id: "acc-9", providerId: "openai",
                displayName: "Personal ChatGPT", planName: "Pro"
            ),
            connectionState: .collecting,
            capabilities: [.tokenHistory, .quotaWindows],
            overlapPolicy: .primary,
            collectionStartDay: "2026-03-12",
            lastSuccessAt: t0,
            coverageNote: "Test coverage note"
        )
        try await store.upsertSource(registration, now: t0)

        let reopened = try makeStore()
        let reloadedSources = try await reopened.sources()
        let restored = try XCTUnwrap(reloadedSources.first)
        XCTAssertEqual(restored.sourceId, "src")
        XCTAssertEqual(restored.displayName, "Codex · Work")
        XCTAssertEqual(restored.harness, HarnessIdentity.codex, "harness identity incl. display name")
        XCTAssertEqual(restored.provider, ProviderIdentity.openai)
        XCTAssertEqual(restored.account?.id, "acc-9")
        XCTAssertEqual(restored.account?.displayName, "Personal ChatGPT")
        XCTAssertEqual(restored.account?.planName, "Pro")
        XCTAssertEqual(restored.connectionState, .collecting)
        XCTAssertEqual(restored.capabilities, [.tokenHistory, .quotaWindows])
        XCTAssertEqual(restored.overlapPolicy, .primary)
        XCTAssertEqual(restored.collectionStartDay, "2026-03-12")
        XCTAssertEqual(restored.lastSuccessAt, t0)
        XCTAssertEqual(restored.coverageNote, "Test coverage note")
    }

    // MARK: - Privacy audit

    func testPrivacyAuditCleanOnCurrentSchema() async throws {
        let store = try makeStore()
        let h21 = try await store.privacyAudit()
        XCTAssertEqual(h21, [])
    }

    func testPrivacyAuditDetectsForbiddenColumns() async throws {
        let store = try makeStore()
        let db = try SQLiteDatabase(path: fileURL.path)
        try db.execute("CREATE TABLE innocent_looksing (fine INTEGER)")
        try db.execute("CREATE TABLE telemetry_extra (id INTEGER PRIMARY KEY, response_text TEXT)")
        let violations = try await store.privacyAudit()
        XCTAssertTrue(violations.contains { $0.contains("telemetry_extra") }, "forbidden table name detected: \(violations)")
        XCTAssertTrue(violations.contains { $0.contains("response_text") }, "forbidden column name detected: \(violations)")
    }

    // MARK: - Helpers

    private func makeRegistration() -> SourceRegistration {
        SourceRegistration(
            sourceId: "src",
            displayName: "Test Source",
            harness: nil,
            provider: nil,
            account: nil,
            connectionState: .connected,
            capabilities: [],
            overlapPolicy: .primary,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: nil
        )
    }

    /// Recreates the original v1 schema by hand (pre-normalized account keys).
    private func createV1Schema(_ db: SQLiteDatabase) throws {
        try db.execute("""
        CREATE TABLE sources (
            source_id TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            harness_id TEXT,
            provider_id TEXT,
            account_id TEXT,
            connection_state TEXT NOT NULL,
            capabilities TEXT NOT NULL DEFAULT '[]',
            overlap_policy TEXT NOT NULL,
            collection_start_day TEXT,
            last_success_at REAL,
            coverage_note TEXT,
            updated_at REAL NOT NULL
        );
        CREATE TABLE day_buckets (
            source_id TEXT NOT NULL,
            account_id TEXT,
            day TEXT NOT NULL,
            bucket_start REAL NOT NULL,
            bucket_end REAL NOT NULL,
            bucket_timezone TEXT,
            revision INTEGER NOT NULL DEFAULT 1,
            updated_at REAL NOT NULL,
            PRIMARY KEY (source_id, account_id, day)
        );
        CREATE TABLE bucket_metrics (
            source_id TEXT NOT NULL,
            account_id TEXT,
            day TEXT NOT NULL,
            metric_key TEXT NOT NULL,
            value REAL,
            unit TEXT NOT NULL,
            basis TEXT NOT NULL,
            coverage TEXT NOT NULL,
            observed_at REAL NOT NULL,
            PRIMARY KEY (source_id, account_id, day, metric_key),
            FOREIGN KEY (source_id, account_id, day)
                REFERENCES day_buckets(source_id, account_id, day)
                ON DELETE CASCADE
        );
        CREATE TABLE events (
            source_id TEXT NOT NULL,
            native_id TEXT NOT NULL,
            account_id TEXT,
            session_id TEXT,
            occurred_at REAL NOT NULL,
            recorded_at REAL NOT NULL,
            metric_key TEXT NOT NULL,
            value REAL NOT NULL,
            unit TEXT NOT NULL,
            basis TEXT NOT NULL,
            PRIMARY KEY (source_id, native_id, metric_key)
        );
        CREATE TABLE import_checkpoints (
            source_id TEXT NOT NULL,
            importer_id TEXT NOT NULL,
            file_identity TEXT NOT NULL,
            byte_offset INTEGER NOT NULL DEFAULT 0,
            line_offset INTEGER NOT NULL DEFAULT 0,
            last_event_native_id TEXT,
            updated_at REAL NOT NULL,
            PRIMARY KEY (source_id, importer_id, file_identity)
        );
        CREATE TABLE quota_accounts (
            bucket_scope_key TEXT PRIMARY KEY,
            account_id TEXT NOT NULL,
            provider_id TEXT NOT NULL,
            bucket_scope_id TEXT NOT NULL,
            display_name TEXT NOT NULL,
            plan_name TEXT,
            observing_source_id TEXT NOT NULL,
            state TEXT NOT NULL,
            origin TEXT NOT NULL,
            observed_at REAL,
            stale_after REAL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE quota_windows (
            bucket_scope_key TEXT NOT NULL,
            window_id TEXT NOT NULL,
            label TEXT NOT NULL,
            duration_minutes INTEGER,
            used_percent REAL,
            used_native REAL,
            limit_native REAL,
            reset_at REAL,
            last_observed_field_at TEXT,
            PRIMARY KEY (bucket_scope_key, window_id),
            FOREIGN KEY (bucket_scope_key)
                REFERENCES quota_accounts(bucket_scope_key)
                ON DELETE CASCADE
        );
        """)
    }
}
