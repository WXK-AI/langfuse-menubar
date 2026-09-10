import Foundation

/// Versioned schema migrations for the Insights store. Every migration step
/// runs inside one transaction; an interrupted upgrade rolls back cleanly and
/// re-runs on next open. Unknown *newer* versions (a store written by a later
/// build) are rejected rather than downgraded.
///
/// Schema (v1):
/// - `sources` — connector registrations (id, identities, state, capabilities)
/// - `day_buckets` — provider daily aggregate buckets, upserted by
///   (source_id, account_id, day); revisions replace, never append.
/// - `events` — normalized delta events with stable native identity for
///   deduplication; bounded retention.
/// - `import_checkpoints` — per-source byte/line offsets so reimport and
///   rotation never double-count.
/// - `quota_accounts` / `quota_windows` — account-scoped quota state with
///   field-wise sparse merge.
/// - `bucket_metrics` — one row per (bucket, metric key) carrying value, unit,
///   basis, coverage, and token semantics.
enum InsightsMigration {
    static let currentVersion = 1

    /// Migrate (or create) the database at `db` to `currentVersion`.
    static func migrate(_ db: SQLiteDatabase) throws {
        let version = try db.userVersion
        guard version <= currentVersion else {
            throw SQLiteDatabase.SQLiteError.stepFailed(
                code: 0,
                operation: "store version \(version) is newer than this build supports (\(currentVersion))"
            )
        }
        guard version < currentVersion else { return }

        try db.transaction {
            if version < 1 {
                try v1(db)
            }
            try db.setUserVersion(currentVersion)
        }
    }

    private static func v1(_ db: SQLiteDatabase) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS sources (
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
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS day_buckets (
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
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS bucket_metrics (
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
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS events (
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
        """)

        try db.execute("""
        CREATE INDEX IF NOT EXISTS idx_events_occurred
            ON events(source_id, occurred_at);
        CREATE INDEX IF NOT EXISTS idx_bucket_metrics_day
            ON bucket_metrics(day);
        CREATE INDEX IF NOT EXISTS idx_day_buckets_day
            ON day_buckets(day);
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS import_checkpoints (
            source_id TEXT NOT NULL,
            importer_id TEXT NOT NULL,
            file_identity TEXT NOT NULL,
            byte_offset INTEGER NOT NULL DEFAULT 0,
            line_offset INTEGER NOT NULL DEFAULT 0,
            last_event_native_id TEXT,
            updated_at REAL NOT NULL,
            PRIMARY KEY (source_id, importer_id, file_identity)
        );
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS quota_accounts (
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
        """)

        try db.execute("""
        CREATE TABLE IF NOT EXISTS quota_windows (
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
