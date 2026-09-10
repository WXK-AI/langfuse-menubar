import Foundation

/// Actor-isolated local Insights store. All writes are transactional; daily
/// aggregate buckets are upserted (a revised bucket replaces, never appends);
/// delta events deduplicate on stable native identity within source scope;
/// import checkpoints survive pruning so reimport cannot double-count.
/// `importBatch` commits imported buckets/events and their checkpoint in one
/// atomic transaction.
///
/// Day buckets are keyed by the non-null normalized `account_key` (empty
/// string for account-less buckets): SQLite treats NULLs in a composite
/// primary key as distinct, so uniqueness is only enforceable with the
/// normalized key (schema v2).
///
/// Privacy: only allowlisted usage metadata and opaque IDs are stored — no
/// prompts, transcripts, tool arguments/results, credentials, or personal file
/// paths ever enter this database. `privacyAudit` checks both table and column
/// names so a regression cannot reintroduce content/credential fields.
actor InsightsStore {
    private let db: SQLiteDatabase

    init(database: SQLiteDatabase) throws {
        self.db = database
        try InsightsMigration.migrate(database)
    }

    /// File-backed store; `nil` database URL gives an in-memory store (tests).
    static func open(url: URL?) throws -> InsightsStore {
        let database: SQLiteDatabase
        if let url {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            database = try SQLiteDatabase(path: url.path)
        } else {
            database = try SQLiteDatabase.inMemory()
        }
        return try InsightsStore(database: database)
    }

    // MARK: - Sources

    func upsertSource(_ registration: SourceRegistration, now: Date) throws {
        let stmt = try db.prepare("""
        INSERT INTO sources
            (source_id, display_name, harness_id, harness_display_name,
             provider_id, provider_display_name, account_id,
             account_display_name, account_plan_name,
             connection_state, capabilities, overlap_policy, collection_start_day,
             last_success_at, coverage_note, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_id) DO UPDATE SET
            display_name=excluded.display_name,
            harness_id=excluded.harness_id,
            harness_display_name=excluded.harness_display_name,
            provider_id=excluded.provider_id,
            provider_display_name=excluded.provider_display_name,
            account_id=excluded.account_id,
            account_display_name=excluded.account_display_name,
            account_plan_name=excluded.account_plan_name,
            connection_state=excluded.connection_state,
            capabilities=excluded.capabilities,
            overlap_policy=excluded.overlap_policy,
            collection_start_day=excluded.collection_start_day,
            last_success_at=excluded.last_success_at,
            coverage_note=excluded.coverage_note,
            updated_at=excluded.updated_at
        """, operation: "upsertSource")

        stmt.bind(1, registration.sourceId)
        stmt.bind(2, registration.displayName)
        stmt.bind(3, registration.harness?.id)
        stmt.bind(4, registration.harness?.displayName)
        stmt.bind(5, registration.provider?.id)
        stmt.bind(6, registration.provider?.displayName)
        stmt.bind(7, registration.account?.id)
        stmt.bind(8, registration.account?.displayName)
        stmt.bind(9, registration.account?.planName)
        stmt.bind(10, registration.connectionState.rawValue)
        stmt.bind(11, registration.capabilities.map(\.rawValue).sorted().joined(separator: ","))
        stmt.bind(12, registration.overlapPolicy.rawValue)
        stmt.bind(13, registration.collectionStartDay)
        stmt.bind(14, registration.lastSuccessAt)
        stmt.bind(15, registration.coverageNote)
        stmt.bind(16, now)
        try stmt.run()
    }

    /// Full identity survives the reload: harness/provider display names and
    /// the complete account identity (id, display name, plan) are restored,
    /// not just opaque ids.
    func sources() throws -> [SourceRegistration] {
        let stmt = try db.prepare("""
        SELECT source_id, display_name,
               harness_id, harness_display_name,
               provider_id, provider_display_name,
               account_id, account_display_name, account_plan_name,
               connection_state, capabilities, overlap_policy,
               collection_start_day, last_success_at, coverage_note
        FROM sources
        """, operation: "loadSources")
        var result: [SourceRegistration] = []
        try stmt.run { s in
            let caps = (s.string(10) ?? "")
                .split(separator: ",")
                .compactMap { SourceCapability(rawValue: String($0)) }
            let harness = s.string(2).map {
                HarnessIdentity(id: $0, displayName: s.string(3) ?? $0)
            }
            let provider = s.string(4).map {
                ProviderIdentity(id: $0, displayName: s.string(5) ?? $0)
            }
            let account = s.string(6).map {
                AccountIdentity(
                    id: $0,
                    providerId: s.string(4) ?? "",
                    displayName: s.string(7) ?? $0,
                    planName: s.string(8)
                )
            }
            result.append(SourceRegistration(
                sourceId: s.string(0) ?? "",
                displayName: s.string(1) ?? "",
                harness: harness,
                provider: provider,
                account: account,
                connectionState: ConnectionState(rawValue: s.string(9) ?? "") ?? .disconnected,
                capabilities: Set(caps),
                overlapPolicy: OverlapPolicy(rawValue: s.string(11) ?? "") ?? .unresolved,
                collectionStartDay: s.string(12),
                lastSuccessAt: s.date(13),
                coverageNote: s.string(14)
            ))
        }
        return result
    }

    /// Connection-scoped deletion: everything a connector produced. Bucket
    /// metrics cascade via FK; the rest is explicit.
    func deleteAllData(sourceId: String) throws {
        try db.transaction {
            try db.execute("DELETE FROM events WHERE source_id='\(escaped(sourceId))'")
            try db.execute("DELETE FROM bucket_metrics WHERE source_id='\(escaped(sourceId))'")
            try db.execute("DELETE FROM day_buckets WHERE source_id='\(escaped(sourceId))'")
            try db.execute("DELETE FROM import_checkpoints WHERE source_id='\(escaped(sourceId))'")
            try db.execute("DELETE FROM quota_accounts WHERE observing_source_id='\(escaped(sourceId))'")
            try db.execute("DELETE FROM sources WHERE source_id='\(escaped(sourceId))'")
        }
    }

    // MARK: - Day buckets (aggregate upserts)

    /// Normalized non-null key for a bucket's account scope.
    static func accountKey(_ accountId: String?) -> String {
        accountId ?? ""
    }

    /// Upsert one provider daily bucket. A bucket already stored with an
    /// equal-or-newer revision makes the write a no-op (idempotent reimport);
    /// a newer revision replaces the old rows entirely — cumulative totals
    /// never append as new usage.
    /// Returns true when the bucket was written or revised.
    @discardableResult
    func upsertDayBucket(_ bucket: ProviderDayBucket, now: Date) throws -> Bool {
        try db.transaction {
            try upsertDayBucketLocked(bucket, now: now)
        }
    }

    /// Non-transactional inner write; call sites inside `importBatch` rely on
    /// the surrounding transaction.
    private func upsertDayBucketLocked(_ bucket: ProviderDayBucket, now: Date) throws -> Bool {
        let key = Self.accountKey(bucket.accountId)
        let existing = try db.prepare(
            "SELECT revision FROM day_buckets WHERE source_id=? AND account_key=? AND day=?",
            operation: "bucketRevision"
        )
        existing.bind(1, bucket.sourceId)
        existing.bind(2, key)
        existing.bind(3, bucket.day)
        if try existing.stepOnce(), let revision = existing.int(0), revision >= bucket.revision {
            return false
        }

        try db.execute("""
        DELETE FROM day_buckets
        WHERE source_id='\(escaped(bucket.sourceId))'
          AND account_key='\(escaped(key))'
          AND day='\(escaped(bucket.day))'
        """)

        let insert = try db.prepare("""
        INSERT INTO day_buckets
            (source_id, account_key, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, operation: "insertDayBucket")
        insert.bind(1, bucket.sourceId)
        insert.bind(2, key)
        insert.bind(3, bucket.accountId)
        insert.bind(4, bucket.day)
        insert.bind(5, bucket.bucketStart)
        insert.bind(6, bucket.bucketEnd)
        insert.bind(7, bucket.bucketTimeZone)
        insert.bind(8, bucket.revision)
        insert.bind(9, now)
        try insert.run()

        for (metricKey, measure) in bucket.metrics {
            let metric = try db.prepare("""
            INSERT INTO bucket_metrics
                (source_id, account_key, day, metric_key, value, unit, basis, coverage, observed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, operation: "insertBucketMetric")
            metric.bind(1, bucket.sourceId)
            metric.bind(2, key)
            metric.bind(3, bucket.day)
            metric.bind(4, metricKey.rawValue)
            metric.bind(5, measure.value)
            metric.bind(6, measure.unit.rawValue)
            metric.bind(7, measure.basis.rawValue)
            metric.bind(8, measure.coverage.rawValue)
            metric.bind(9, measure.observedAt)
            try metric.run()
        }
        return true
    }

    /// Load day buckets for sources/days, ordered by day, with their metrics.
    func dayBuckets(
        sourceIds: Set<String>,
        fromDay: String,
        toDay: String
    ) throws -> [ProviderDayBucket] {
        guard !sourceIds.isEmpty else { return [] }
        let inList = sourceIds.map { "'\(escaped($0))'" }.joined(separator: ",")
        let bucketStmt = try db.prepare("""
        SELECT source_id, account_id, day, bucket_start, bucket_end, bucket_timezone, revision
        FROM day_buckets
        WHERE source_id IN (\(inList)) AND day >= ? AND day <= ?
        ORDER BY day, source_id
        """, operation: "loadDayBuckets")
        bucketStmt.bind(1, fromDay)
        bucketStmt.bind(2, toDay)

        var result: [ProviderDayBucket] = []
        try bucketStmt.run { s in
            result.append(ProviderDayBucket(
                sourceId: s.string(0) ?? "",
                accountId: s.string(1),
                day: s.string(2) ?? "",
                bucketStart: s.date(3) ?? .distantPast,
                bucketEnd: s.date(4) ?? .distantPast,
                bucketTimeZone: s.string(5),
                metrics: [:],
                revision: s.int(6) ?? 0
            ))
        }

        let metricStmt = try db.prepare("""
        SELECT source_id, account_key, day, metric_key, value, unit, basis, coverage, observed_at
        FROM bucket_metrics
        WHERE source_id IN (\(inList)) AND day >= ? AND day <= ?
        ORDER BY day, source_id
        """, operation: "loadBucketMetrics")
        metricStmt.bind(1, fromDay)
        metricStmt.bind(2, toDay)
        var metricsByBucket: [String: [UsageMetricKey: UsageMeasure]] = [:]
        try metricStmt.run { s in
            guard let keyRaw = s.string(3), let key = UsageMetricKey(rawValue: keyRaw),
                  let unitRaw = s.string(5), let unit = UsageUnit(rawValue: unitRaw),
                  let basisRaw = s.string(6), let basis = UsageBasis(rawValue: basisRaw),
                  let coverageRaw = s.string(7), let coverage = CoverageState(rawValue: coverageRaw) else {
                return
            }
            let dictKey = "\(s.string(0) ?? "")|\(s.string(1) ?? "")|\(s.string(2) ?? "")"
            metricsByBucket[dictKey, default: [:]][key] = UsageMeasure(
                value: s.double(4),
                unit: unit,
                basis: basis,
                coverage: coverage,
                sourceId: s.string(0) ?? "",
                harnessId: nil,
                providerId: nil,
                accountId: s.string(1) ?? "",
                scopeStart: .distantPast,
                scopeEnd: .distantPast,
                bucketTimeZoneIdentifier: nil,
                observedAt: s.date(8) ?? .distantPast
            )
        }
        for index in result.indices {
            let b = result[index]
            result[index].metrics = metricsByBucket["\(b.sourceId)|\(Self.accountKey(b.accountId))|\(b.day)"] ?? [:]
        }
        return result
    }

    // MARK: - Events (delta, deduplicated)

    /// Normalized delta event awaiting storage.
    struct NormalizedEvent: Sendable {
        var sourceId: String
        var nativeId: String
        var accountId: String?
        var sessionId: String?
        var occurredAt: Date
        var metricKey: UsageMetricKey
        var value: Double
        var unit: UsageUnit
        var basis: UsageBasis
    }

    /// Insert normalized delta events. Rows whose (source, nativeId, metricKey)
    /// already exist are skipped (idempotent reimport, replay, branch revisit).
    /// Returns the number of newly inserted rows.
    @discardableResult
    func insertEvents(_ events: [NormalizedEvent], recordedAt: Date) throws -> Int {
        try db.transaction {
            try insertEventsLocked(events, recordedAt: recordedAt)
        }
    }

    @discardableResult
    private func insertEventsLocked(_ events: [NormalizedEvent], recordedAt: Date) throws -> Int {
        let stmt = try db.prepare("""
        INSERT OR IGNORE INTO events
            (source_id, native_id, account_id, session_id, occurred_at, recorded_at, metric_key, value, unit, basis)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, operation: "insertEvent")
        var inserted = 0
        for event in events {
            stmt.reset()
            stmt.bind(1, event.sourceId)
            stmt.bind(2, event.nativeId)
            stmt.bind(3, event.accountId)
            stmt.bind(4, event.sessionId)
            stmt.bind(5, event.occurredAt)
            stmt.bind(6, recordedAt)
            stmt.bind(7, event.metricKey.rawValue)
            stmt.bind(8, event.value)
            stmt.bind(9, event.unit.rawValue)
            stmt.bind(10, event.basis.rawValue)
            try stmt.run()
            inserted += db.changes
        }
        return inserted
    }

    // MARK: - Atomic import

    /// Import checkpoint identifying a file/importer position.
    struct ImportCheckpoint: Sendable {
        var sourceId: String
        var importerId: String
        var fileIdentity: String
        var byteOffset: Int
        var lineOffset: Int
        var lastEventNativeId: String?
    }

    /// Commit imported buckets, deduplicated events, and their import
    /// checkpoint in ONE transaction: an interrupted or cancelled import
    /// leaves neither partial rows nor a checkpoint that would skip them on
    /// retry (and a committed checkpoint never orphans uncommitted rows).
    /// Returns the number of events newly inserted.
    @discardableResult
    func importBatch(
        buckets: [ProviderDayBucket],
        events: [NormalizedEvent],
        checkpoint: ImportCheckpoint?,
        now: Date
    ) throws -> Int {
        try db.transaction {
            var insertedEvents = 0
            for bucket in buckets {
                _ = try upsertDayBucketLocked(bucket, now: now)
            }
            if !events.isEmpty {
                insertedEvents = try insertEventsLocked(events, recordedAt: now)
            }
            if let checkpoint {
                try recordCheckpointLocked(checkpoint, now: now)
            }
            return insertedEvents
        }
    }

    // MARK: - Import checkpoints

    /// Record an import checkpoint (standalone, still transactional).
    func recordCheckpoint(_ checkpoint: ImportCheckpoint, now: Date) throws {
        try db.transaction {
            try recordCheckpointLocked(checkpoint, now: now)
        }
    }

    private func recordCheckpointLocked(_ checkpoint: ImportCheckpoint, now: Date) throws {
        let stmt = try db.prepare("""
        INSERT INTO import_checkpoints
            (source_id, importer_id, file_identity, byte_offset, line_offset, last_event_native_id, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_id, importer_id, file_identity) DO UPDATE SET
            byte_offset=excluded.byte_offset,
            line_offset=excluded.line_offset,
            last_event_native_id=excluded.last_event_native_id,
            updated_at=excluded.updated_at
        """, operation: "recordCheckpoint")
        stmt.bind(1, checkpoint.sourceId)
        stmt.bind(2, checkpoint.importerId)
        stmt.bind(3, checkpoint.fileIdentity)
        stmt.bind(4, checkpoint.byteOffset)
        stmt.bind(5, checkpoint.lineOffset)
        stmt.bind(6, checkpoint.lastEventNativeId)
        stmt.bind(7, now)
        try stmt.run()
    }

    func checkpoint(sourceId: String, importerId: String, fileIdentity: String) throws -> ImportCheckpoint? {
        let stmt = try db.prepare("""
        SELECT byte_offset, line_offset, last_event_native_id
        FROM import_checkpoints
        WHERE source_id=? AND importer_id=? AND file_identity=?
        """, operation: "loadCheckpoint")
        stmt.bind(1, sourceId)
        stmt.bind(2, importerId)
        stmt.bind(3, fileIdentity)
        if try stmt.stepOnce() {
            return ImportCheckpoint(
                sourceId: sourceId,
                importerId: importerId,
                fileIdentity: fileIdentity,
                byteOffset: stmt.int(0) ?? 0,
                lineOffset: stmt.int(1) ?? 0,
                lastEventNativeId: stmt.string(2)
            )
        }
        return nil
    }

    // MARK: - Quota

    /// Stable key for one (provider, account, bucketScope) group.
    static func quotaScopeKey(accountId: String, providerId: String, bucketScopeId: String) -> String {
        "\(providerId)|\(accountId)|\(bucketScopeId)"
    }

    /// Apply a sparse quota patch. Window fields are tri-state: absent
    /// preserves the stored value, `.clear` erases it, `.set` replaces it.
    /// Account-level fields that are nil preserve stored values.
    func applyQuotaPatch(_ patch: QuotaAccountPatch) throws {
        try db.transaction {
            let key = Self.quotaScopeKey(
                accountId: patch.account.id,
                providerId: patch.account.providerId,
                bucketScopeId: patch.bucketScopeId
            )
            let upsert = try db.prepare("""
            INSERT INTO quota_accounts
                (bucket_scope_key, account_id, provider_id, bucket_scope_id, display_name, plan_name,
                 observing_source_id, state, origin, observed_at, stale_after, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(bucket_scope_key) DO UPDATE SET
                display_name=excluded.display_name,
                plan_name=COALESCE(excluded.plan_name, quota_accounts.plan_name),
                observing_source_id=excluded.observing_source_id,
                state=excluded.state,
                origin=excluded.origin,
                observed_at=COALESCE(excluded.observed_at, quota_accounts.observed_at),
                stale_after=excluded.stale_after,
                updated_at=excluded.updated_at
            """, operation: "upsertQuotaAccount")
            let now = patch.observedAt ?? patch.windows.first?.observedAt ?? Date()
            upsert.bind(1, key)
            upsert.bind(2, patch.account.id)
            upsert.bind(3, patch.account.providerId)
            upsert.bind(4, patch.bucketScopeId)
            upsert.bind(5, patch.account.displayName)
            upsert.bind(6, patch.account.planName)
            upsert.bind(7, patch.observingSourceId)
            upsert.bind(8, patch.state.rawValue)
            upsert.bind(9, patch.origin.rawValue)
            upsert.bind(10, patch.observedAt)
            upsert.bind(11, patch.staleAfter)
            upsert.bind(12, now)
            try upsert.run()

            for window in patch.windows {
                try applyQuotaWindowPatchLocked(key: key, window: window)
            }
        }
    }

    private func applyQuotaWindowPatchLocked(key: String, window: QuotaWindowPatch) throws {
        let existing = try db.prepare("""
        SELECT label, duration_minutes, used_percent, used_native, limit_native, reset_at, last_observed_field_at
        FROM quota_windows WHERE bucket_scope_key=? AND window_id=?
        """, operation: "loadQuotaWindow")
        existing.bind(1, key)
        existing.bind(2, window.id)
        var storedLabel: String?
        var storedDuration: Int?
        var storedPercent: Double?
        var storedUsed: Double?
        var storedLimit: Double?
        var storedReset: Date?
        var storedFieldTimes: [String: Date] = [:]
        if try existing.stepOnce() {
            storedLabel = existing.string(0)
            storedDuration = existing.int(1)
            storedPercent = existing.double(2)
            storedUsed = existing.double(3)
            storedLimit = existing.double(4)
            storedReset = existing.date(5)
            storedFieldTimes = Self.decodeFieldTimes(existing.string(6))
        }

        // Tri-state application per field.
        func apply<T>(_ patch: Patched<T>, _ stored: T?) -> T? {
            switch patch {
            case .absent: return stored
            case .clear: return nil
            case .set(let value): return value
            }
        }
        let label = window.label ?? storedLabel ?? window.id
        let duration = apply(window.durationMinutes, storedDuration)
        let percent = apply(window.usedPercent, storedPercent)
        let used = apply(window.usedNative, storedUsed)
        let limit = apply(window.limitNative, storedLimit)
        let reset = apply(window.resetAt, storedReset)

        // Per-field observation timestamps: carried fields stamp their own
        // name; timestamps for preserved fields survive from the stored row.
        var fieldTimes = storedFieldTimes
        func stamp<T>(_ patch: Patched<T>, _ name: String) {
            if !patch.isAbsent {
                fieldTimes[name] = window.observedAt
            }
        }
        stamp(window.usedPercent, "usedPercent")
        stamp(window.usedNative, "usedNative")
        stamp(window.limitNative, "limitNative")
        stamp(window.resetAt, "resetAt")
        stamp(window.durationMinutes, "durationMinutes")

        let upsert = try db.prepare("""
        INSERT INTO quota_windows
            (bucket_scope_key, window_id, label, duration_minutes, used_percent, used_native, limit_native, reset_at, last_observed_field_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(bucket_scope_key, window_id) DO UPDATE SET
            label=excluded.label,
            duration_minutes=excluded.duration_minutes,
            used_percent=excluded.used_percent,
            used_native=excluded.used_native,
            limit_native=excluded.limit_native,
            reset_at=excluded.reset_at,
            last_observed_field_at=excluded.last_observed_field_at
        """, operation: "upsertQuotaWindow")
        upsert.bind(1, key)
        upsert.bind(2, window.id)
        upsert.bind(3, label)
        upsert.bind(4, duration)
        upsert.bind(5, percent)
        upsert.bind(6, used)
        upsert.bind(7, limit)
        upsert.bind(8, reset)
        upsert.bind(9, Self.encodeFieldTimes(fieldTimes))
        try upsert.run()
    }

    /// JSON round-trip for the per-field observation timestamps.
    private static func encodeFieldTimes(_ times: [String: Date]) -> String {
        let raw = times.mapValues { $0.timeIntervalSince1970 }
        guard let data = try? JSONSerialization.data(withJSONObject: raw),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    private static func decodeFieldTimes(_ raw: String?) -> [String: Date] {
        guard let raw,
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double] else {
            return [:]
        }
        return dict.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Load stored quota state (all accounts). `now` evaluates staleness:
    /// an account whose `staleAfter` passed without a fresh observation is
    /// reported as `.stale` — never as zero usage.
    func quotaAccounts(now: Date) throws -> [QuotaAccountState] {
        let accounts = try db.prepare("""
        SELECT bucket_scope_key, account_id, provider_id, bucket_scope_id, display_name, plan_name,
               observing_source_id, state, origin, observed_at, stale_after
        FROM quota_accounts
        """, operation: "loadQuotaAccounts")

        var states: [String: QuotaAccountState] = [:]
        try accounts.run { s in
            guard let key = s.string(0),
                  let accountId = s.string(1),
                  let providerId = s.string(2),
                  let sourceId = s.string(6) else { return }
            let storedState = QuotaState(rawValue: s.string(7) ?? "") ?? .unavailable
            let staleAfter = s.date(10)
            // Past staleAfter without a newer observation → stale, not zero.
            let effectiveState: QuotaState
            if staleAfter != nil && staleAfter! <= now {
                effectiveState = .stale
            } else {
                effectiveState = storedState
            }
            states[key] = QuotaAccountState(
                account: AccountIdentity(
                    id: accountId,
                    providerId: providerId,
                    displayName: s.string(4) ?? accountId,
                    planName: s.string(5)
                ),
                bucketScopeId: s.string(3) ?? "",
                observingSourceId: sourceId,
                state: effectiveState,
                origin: QuotaObservationOrigin(rawValue: s.string(8) ?? "") ?? .poll,
                observedAt: s.date(9),
                staleAfter: staleAfter,
                windows: []
            )
        }

        let windows = try db.prepare("""
        SELECT bucket_scope_key, window_id, label, duration_minutes, used_percent, used_native, limit_native, reset_at, last_observed_field_at
        FROM quota_windows
        """, operation: "loadQuotaWindows")
        try windows.run { s in
            guard let key = s.string(0), let id = s.string(1), states[key] != nil else { return }
            states[key]?.windows.append(QuotaWindowState(
                id: id,
                label: s.string(2) ?? id,
                durationMinutes: s.int(3),
                usedPercent: s.double(4),
                usedNative: s.double(5),
                limitNative: s.double(6),
                resetAt: s.date(7),
                lastObservedFieldAt: Self.decodeFieldTimes(s.string(8))
            ))
        }
        return Array(states.values)
    }

    // MARK: - Retention

    /// Prune normalized events older than `cutoff`. Dedup identity for the
    /// reimportable horizon is preserved by import checkpoints, so pruning
    /// cannot make the same source history count twice when reimported.
    @discardableResult
    func pruneEvents(olderThan cutoff: Date) throws -> Int {
        let stmt = try db.prepare(
            "DELETE FROM events WHERE occurred_at < ?",
            operation: "pruneEvents"
        )
        stmt.bind(1, cutoff)
        try stmt.run()
        return db.changes
    }

    // MARK: - Counts (single-row result sets: step exactly once)

    func eventCount() throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM events", operation: "countEvents")
        if try stmt.stepOnce() {
            return stmt.int(0) ?? 0
        }
        return 0
    }

    func bucketCount() throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM day_buckets", operation: "countBuckets")
        if try stmt.stepOnce() {
            return stmt.int(0) ?? 0
        }
        return 0
    }

    func sourceCount() throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM sources", operation: "countSources")
        if try stmt.stepOnce() {
            return stmt.int(0) ?? 0
        }
        return 0
    }

    // MARK: - Privacy guard

    /// Verifies neither table names nor column names anywhere in the schema
    /// carry content/credential semantics (a regression guard: message,
    /// transcript, credential, secret fields must never be added).
    func privacyAudit() throws -> [String] {
        var violations: [String] = []
        let forbidden = [
            "prompt", "response", "transcript", "credential", "secret",
            "api_key", "apikey", "cookie", "message", "content", "password",
            "token_text", "bearer", "session_key",
        ]
        let tables = try db.prepare(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
            operation: "privacyTables"
        )
        var tableNames: [String] = []
        try tables.run { s in
            if let name = s.string(0) {
                tableNames.append(name)
                let lowered = name.lowercased()
                for word in forbidden where lowered.contains(word) {
                    violations.append("table \(name)")
                }
            }
        }
        for table in tableNames {
            let columns = try db.prepare("PRAGMA table_info(\(table))", operation: "privacyColumns")
            try columns.run { s in
                guard let column = s.string(1) else { return }
                let lowered = column.lowercased()
                for word in forbidden where lowered.contains(word) {
                    violations.append("column \(table).\(column)")
                }
            }
        }
        return violations
    }

    // MARK: - Helpers

    private func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }
}
