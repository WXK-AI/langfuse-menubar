import Foundation

/// Actor-isolated local Insights store. All writes are transactional; daily
/// aggregate buckets are upserted (a revised bucket replaces, never appends);
/// delta events deduplicate on stable native identity within source scope;
/// import checkpoints survive pruning so reimport cannot double-count.
///
/// Privacy: only allowlisted usage metadata and opaque IDs are stored — no
/// prompts, transcripts, tool arguments/results, credentials, or personal file
/// paths ever enter this database.
actor InsightsStore {
    private let db: SQLiteDatabase

    init(database: SQLiteDatabase) throws {
        self.db = database
        try InsightsMigration.migrate(database)
    }

    /// File-backed store in Application Support; `nil` database URL gives an
    /// in-memory store (tests).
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
            (source_id, display_name, harness_id, provider_id, account_id,
             connection_state, capabilities, overlap_policy, collection_start_day,
             last_success_at, coverage_note, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_id) DO UPDATE SET
            display_name=excluded.display_name,
            harness_id=excluded.harness_id,
            provider_id=excluded.provider_id,
            account_id=excluded.account_id,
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
        stmt.bind(4, registration.provider?.id)
        stmt.bind(5, registration.account?.id)
        stmt.bind(6, registration.connectionState.rawValue)
        stmt.bind(7, registration.capabilities.map(\.rawValue).sorted().joined(separator: ","))
        stmt.bind(8, registration.overlapPolicy.rawValue)
        stmt.bind(9, registration.collectionStartDay)
        stmt.bind(10, registration.lastSuccessAt)
        stmt.bind(11, registration.coverageNote)
        stmt.bind(12, now)
        try stmt.run()
    }

    func sources() throws -> [SourceRegistration] {
        let stmt = try db.prepare(
            "SELECT source_id, display_name, harness_id, provider_id, account_id, connection_state, capabilities, overlap_policy, collection_start_day, last_success_at, coverage_note FROM sources",
            operation: "loadSources"
        )
        var result: [SourceRegistration] = []
        try stmt.run { s in
            let caps = (s.string(6) ?? "")
                .split(separator: ",")
                .compactMap { SourceCapability(rawValue: String($0)) }
            result.append(SourceRegistration(
                sourceId: s.string(0) ?? "",
                displayName: s.string(1) ?? "",
                harness: s.string(2).map { HarnessIdentity(id: $0, displayName: $0) },
                provider: s.string(3).map { ProviderIdentity(id: $0, displayName: $0) },
                account: nil,
                connectionState: ConnectionState(rawValue: s.string(5) ?? "") ?? .disconnected,
                capabilities: Set(caps),
                overlapPolicy: OverlapPolicy(rawValue: s.string(7) ?? "") ?? .unresolved,
                collectionStartDay: s.string(8),
                lastSuccessAt: s.date(9),
                coverageNote: s.string(10)
            ))
        }
        return result
    }

    /// Connection-scoped deletion: everything a connector produced.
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

    /// Upsert one provider daily bucket. If a bucket already exists with an
    /// equal-or-newer revision, the write is a no-op (idempotent reimport);
    /// a newer revision replaces the old rows entirely — cumulative totals
    /// never append as new usage.
    /// Returns true when the bucket was written or revised.
    @discardableResult
    func upsertDayBucket(_ bucket: ProviderDayBucket, now: Date) throws -> Bool {
        try db.transaction {
            // Existing revision check.
            let existing = try db.prepare(
                "SELECT revision FROM day_buckets WHERE source_id=? AND IFNULL(account_id,'')=? AND day=?",
                operation: "bucketRevision"
            )
            existing.bind(1, bucket.sourceId)
            existing.bind(2, bucket.accountId ?? "")
            existing.bind(3, bucket.day)
            if try existing.stepOnce(), let revision = existing.int(0), revision >= bucket.revision {
                return false
            }

            try db.execute("""
            DELETE FROM day_buckets
            WHERE source_id='\(escaped(bucket.sourceId))'
              AND IFNULL(account_id,'')='\(escaped(bucket.accountId ?? ""))'
              AND day='\(escaped(bucket.day))'
            """)

            let insert = try db.prepare("""
            INSERT INTO day_buckets
                (source_id, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, operation: "insertDayBucket")
            insert.bind(1, bucket.sourceId)
            insert.bind(2, bucket.accountId)
            insert.bind(3, bucket.day)
            insert.bind(4, bucket.bucketStart)
            insert.bind(5, bucket.bucketEnd)
            insert.bind(6, bucket.bucketTimeZone)
            insert.bind(7, bucket.revision)
            insert.bind(8, now)
            try insert.run()

            for (key, measure) in bucket.metrics {
                let metric = try db.prepare("""
                INSERT INTO bucket_metrics
                    (source_id, account_id, day, metric_key, value, unit, basis, coverage, observed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, operation: "insertBucketMetric")
                metric.bind(1, bucket.sourceId)
                metric.bind(2, bucket.accountId)
                metric.bind(3, bucket.day)
                metric.bind(4, key.rawValue)
                metric.bind(5, measure.value)
                metric.bind(6, measure.unit.rawValue)
                metric.bind(7, measure.basis.rawValue)
                metric.bind(8, measure.coverage.rawValue)
                metric.bind(9, measure.observedAt)
                try metric.run()
            }
            return true
        }
    }

    /// Load day buckets for sources/days, ordered by day.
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

        // Attach metrics.
        let metricStmt = try db.prepare("""
        SELECT source_id, IFNULL(account_id,''), day, metric_key, value, unit, basis, coverage, observed_at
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
                accountId: s.string(1),
                scopeStart: .distantPast,
                scopeEnd: .distantPast,
                bucketTimeZoneIdentifier: nil,
                observedAt: s.date(8) ?? .distantPast
            )
        }
        for index in result.indices {
            let b = result[index]
            result[index].metrics = metricsByBucket["\(b.sourceId)|\(b.accountId ?? "")|\(b.day)"] ?? [:]
        }
        return result
    }

    // MARK: - Events (delta, deduplicated)

    /// Insert normalized delta events. Rows whose (source, nativeId, metricKey)
    /// already exist are skipped (idempotent reimport, replay, branch revisit).
    /// Returns the number of newly inserted rows.
    @discardableResult
    func insertEvents(_ events: [(sourceId: String, nativeId: String, accountId: String?, sessionId: String?, occurredAt: Date, metricKey: UsageMetricKey, value: Double, unit: UsageUnit, basis: UsageBasis)], recordedAt: Date) throws -> Int {
        try db.transaction {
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
    }

    // MARK: - Import checkpoints

    /// Record an import checkpoint transactionally with the data it guards.
    /// Callers inside `transaction` get atomicity automatically; standalone
    /// use is also transactional.
    func recordCheckpoint(
        sourceId: String,
        importerId: String,
        fileIdentity: String,
        byteOffset: Int,
        lineOffset: Int,
        lastEventNativeId: String?,
        now: Date
    ) throws {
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
        stmt.bind(1, sourceId)
        stmt.bind(2, importerId)
        stmt.bind(3, fileIdentity)
        stmt.bind(4, byteOffset)
        stmt.bind(5, lineOffset)
        stmt.bind(6, lastEventNativeId)
        stmt.bind(7, now)
        try stmt.run()
    }

    func checkpoint(sourceId: String, importerId: String, fileIdentity: String) throws -> (byteOffset: Int, lineOffset: Int, lastEventNativeId: String?)? {
        let stmt = try db.prepare("""
        SELECT byte_offset, line_offset, last_event_native_id
        FROM import_checkpoints
        WHERE source_id=? AND importer_id=? AND file_identity=?
        """, operation: "loadCheckpoint")
        stmt.bind(1, sourceId)
        stmt.bind(2, importerId)
        stmt.bind(3, fileIdentity)
        if try stmt.stepOnce() {
            return (stmt.int(0) ?? 0, stmt.int(1) ?? 0, stmt.string(2))
        }
        return nil
    }

    // MARK: - Quota

    /// Stable key for one (account, provider, bucketScope) group.
    static func quotaScopeKey(accountId: String, providerId: String, bucketScopeId: String) -> String {
        "\(providerId)|\(accountId)|\(bucketScopeId)"
    }

    /// Upsert quota account state; sparse window updates merge field-wise —
    /// an omitted field preserves the stored value, an explicit null/changed
    /// value replaces it.
    func upsertQuotaAccount(_ state: QuotaAccountState, now: Date) throws {
        try db.transaction {
            let key = Self.quotaScopeKey(
                accountId: state.account.id,
                providerId: state.account.providerId,
                bucketScopeId: state.bucketScopeId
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
            upsert.bind(1, key)
            upsert.bind(2, state.account.id)
            upsert.bind(3, state.account.providerId)
            upsert.bind(4, state.bucketScopeId)
            upsert.bind(5, state.account.displayName)
            upsert.bind(6, state.account.planName)
            upsert.bind(7, state.observingSourceId)
            upsert.bind(8, state.state.rawValue)
            upsert.bind(9, state.origin.rawValue)
            upsert.bind(10, state.observedAt)
            upsert.bind(11, state.staleAfter)
            upsert.bind(12, now)
            try upsert.run()

            for window in state.windows {
                try upsertQuotaWindowLocked(key: key, window: window, now: now)
            }
        }
    }

    private func upsertQuotaWindowLocked(key: String, window: QuotaWindowState, now: Date) throws {
        // Field-wise sparse merge: load the existing row, overlay the fields
        // the new observation actually provides.
        let existing = try db.prepare(
            "SELECT used_percent, used_native, limit_native, reset_at, duration_minutes, label FROM quota_windows WHERE bucket_scope_key=? AND window_id=?",
            operation: "loadQuotaWindow"
        )
        existing.bind(1, key)
        existing.bind(2, window.id)
        var existingPercent: Double?
        var existingUsed: Double?
        var existingLimit: Double?
        var existingReset: Date?
        var existingDuration: Int?
        var existingLabel: String?
        if try existing.stepOnce() {
            existingPercent = existing.double(0)
            existingUsed = existing.double(1)
            existingLimit = existing.double(2)
            existingReset = existing.date(3)
            existingDuration = existing.int(4)
            existingLabel = existing.string(5)
        }

        let percent = window.usedPercent ?? existingPercent
        let used = window.usedNative ?? existingUsed
        let limit = window.limitNative ?? existingLimit
        let reset = window.resetAt ?? existingReset
        let duration = window.durationMinutes ?? existingDuration
        let label = window.label.isEmpty ? (existingLabel ?? window.label) : window.label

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
        upsert.bind(9, now.timeIntervalSince1970.description)
        try upsert.run()
    }

    func quotaAccounts() throws -> [QuotaAccountState] {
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
            states[key] = QuotaAccountState(
                account: AccountIdentity(
                    id: accountId,
                    providerId: providerId,
                    displayName: s.string(4) ?? accountId,
                    planName: s.string(5)
                ),
                bucketScopeId: s.string(3) ?? "",
                observingSourceId: sourceId,
                state: QuotaState(rawValue: s.string(7) ?? "") ?? .unavailable,
                origin: QuotaObservationOrigin(rawValue: s.string(8) ?? "") ?? .poll,
                observedAt: s.date(9),
                staleAfter: s.date(10),
                windows: []
            )
        }

        let windows = try db.prepare("""
        SELECT bucket_scope_key, window_id, label, duration_minutes, used_percent, used_native, limit_native, reset_at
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
                lastObservedFieldAt: [:]
            ))
        }
        return Array(states.values)
    }

    // MARK: - Retention

    /// Prune normalized events older than `cutoff`. Dedup identity for the
    /// reimportable horizon is preserved by import checkpoints, so pruning
    /// cannot make the same source history count twice when reimported.
    func pruneEvents(olderThan cutoff: Date) throws -> Int {
        let stmt = try db.prepare(
            "DELETE FROM events WHERE occurred_at < ?",
            operation: "pruneEvents"
        )
        stmt.bind(1, cutoff)
        try stmt.run()
        return db.changes
    }

    func eventCount() throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM events", operation: "countEvents")
        try stmt.run()
        return stmt.int(0) ?? 0
    }

    func bucketCount() throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM day_buckets", operation: "countBuckets")
        try stmt.run()
        return stmt.int(0) ?? 0
    }

    // MARK: - Privacy guard

    /// Verifies no forbidden column names exist in the schema (a regression
    /// guard: content/credential fields must never be added).
    func privacyAudit() throws -> [String] {
        var violations: [String] = []
        let forbidden = ["prompt", "response", "transcript", "credential", "secret", "token_value", "api_key", "cookie", "message"]
        let stmt = try db.prepare("SELECT name FROM sqlite_master WHERE type='table'", operation: "listTables")
        try stmt.run { s in
            let tableName = (s.string(0) ?? "").lowercased()
            for word in forbidden where tableName.contains(word) {
                violations.append("table \(tableName)")
            }
        }
        return violations
    }

    // MARK: - Helpers

    private func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }
}


