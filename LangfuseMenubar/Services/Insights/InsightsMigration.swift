import Foundation

/// Versioned schema migrations for the Insights store. Every migration step
/// runs inside one transaction; an interrupted upgrade rolls back cleanly and
/// re-runs on next open. Unknown *newer* versions (a store written by a later
/// build) are rejected rather than downgraded.
///
/// Schema history:
/// - v1: sources, day_buckets/bucket_metrics keyed by (source_id, account_id,
///   day) with a nullable account_id, events, import_checkpoints,
///   quota_accounts/quota_windows.
/// - v2: day_buckets/bucket_metrics rebuilt with a non-null normalized
///   `account_key` (empty string for account-less buckets) — SQLite treats
///   NULLs in a composite primary key as distinct, so v1 uniqueness never
///   actually held for nil-account buckets. `sources` gains
///   harness/provider/account display-name and plan columns so full identity
///   survives a reload.
enum InsightsMigration {
    static let currentVersion = 2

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
            if version < 2 {
                try v2(db)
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

    /// v2: rebuild day_buckets/bucket_metrics with a normalized non-null
    /// `account_key` (nullable account_id made composite-key uniqueness
    /// unenforceable in v1), and extend `sources` with identity display fields.
    /// Data is preserved: v1 rows migrate into the new tables, and duplicate
    /// rows that v1 tolerated for NULL account ids (NULLs are distinct keys in
    /// SQLite) collapse to the highest-revision row per (source, account, day).
    private static func v2(_ db: SQLiteDatabase) throws {
        // Sources: additive columns only — ALTER TABLE inside the migration
        // transaction is safe because these columns start NULL.
        try db.execute("ALTER TABLE sources ADD COLUMN harness_display_name TEXT")
        try db.execute("ALTER TABLE sources ADD COLUMN provider_display_name TEXT")
        try db.execute("ALTER TABLE sources ADD COLUMN account_display_name TEXT")
        try db.execute("ALTER TABLE sources ADD COLUMN account_plan_name TEXT")

        // Rename the old tables out of the way first. RENAMING (rather than
        // dropping the child early) keeps the FK graph consistent under
        // foreign_keys=ON, and lets both old tables' data be copied.
        // Renames also re-point bucket_metrics' FK at day_buckets_old.
        try db.execute("ALTER TABLE day_buckets RENAME TO day_buckets_old")
        try db.execute("ALTER TABLE bucket_metrics RENAME TO bucket_metrics_old")

        try db.execute("""
        CREATE TABLE day_buckets (
            source_id TEXT NOT NULL,
            account_key TEXT NOT NULL DEFAULT '',
            account_id TEXT,
            day TEXT NOT NULL,
            bucket_start REAL NOT NULL,
            bucket_end REAL NOT NULL,
            bucket_timezone TEXT,
            revision INTEGER NOT NULL DEFAULT 1,
            updated_at REAL NOT NULL,
            PRIMARY KEY (source_id, account_key, day)
        );
        """)

        // Deduplicating copy: keep the highest-revision row per normalized
        // key (tie-break on updated_at, then rowid) — v1 could hold several
        // NULL-account rows per day, which would silently double-count.
        try db.execute("""
        INSERT INTO day_buckets
            (source_id, account_key, account_id, day, bucket_start, bucket_end, bucket_timezone, revision, updated_at)
        SELECT b.source_id, IFNULL(b.account_id, ''), b.account_id, b.day,
               b.bucket_start, b.bucket_end, b.bucket_timezone, b.revision, b.updated_at
        FROM day_buckets_old b
        WHERE b.rowid = (
            SELECT c.rowid FROM day_buckets_old c
            WHERE c.source_id = b.source_id
              AND IFNULL(c.account_id, '') = IFNULL(b.account_id, '')
              AND c.day = b.day
            ORDER BY c.revision DESC, c.updated_at DESC, c.rowid DESC
            LIMIT 1
        )
        """)

        try db.execute("""
        CREATE TABLE bucket_metrics (
            source_id TEXT NOT NULL,
            account_key TEXT NOT NULL DEFAULT '',
            day TEXT NOT NULL,
            metric_key TEXT NOT NULL,
            value REAL,
            unit TEXT NOT NULL,
            basis TEXT NOT NULL,
            coverage TEXT NOT NULL,
            observed_at REAL NOT NULL,
            PRIMARY KEY (source_id, account_key, day, metric_key),
            FOREIGN KEY (source_id, account_key, day)
                REFERENCES day_buckets(source_id, account_key, day)
                ON DELETE CASCADE
        );
        """)

        // Metric rows follow their buckets; OR IGNORE collapses v1's duplicate
        // NULL-account rows (their parents already deduplicated above).
        try db.execute("""
        INSERT OR IGNORE INTO bucket_metrics
            (source_id, account_key, day, metric_key, value, unit, basis, coverage, observed_at)
        SELECT source_id, IFNULL(account_id, ''), day, metric_key, value, unit, basis, coverage, observed_at
        FROM bucket_metrics_old
        """)

        try db.execute("DROP TABLE bucket_metrics_old")
        try db.execute("DROP TABLE day_buckets_old")
        try db.execute("CREATE INDEX IF NOT EXISTS idx_day_buckets_day ON day_buckets(day)")
        try db.execute("CREATE INDEX IF NOT EXISTS idx_bucket_metrics_day ON bucket_metrics(day)")
    }
}
