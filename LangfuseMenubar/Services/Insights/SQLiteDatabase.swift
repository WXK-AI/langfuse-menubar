import Foundation
import SQLite3

/// Minimal, deliberate SQLite access layer over the system libsqlite3.
/// No third-party dependency; the surface is intentionally small: prepared
/// statements, binding, stepping, and transactions. All calls are serialized
/// behind the InsightsStore actor in normal use.
///
/// Errors are sanitized: message strings carry SQLite result codes and the
/// failing operation name only — never SQL text with bound values (which could
/// contain user paths) and never credential material (which never reaches the
/// database in the first place).
final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private let path: String

    enum SQLiteError: Error, Equatable, LocalizedError {
        case openFailed(code: Int32)
        case prepareFailed(code: Int32, operation: String)
        case stepFailed(code: Int32, operation: String)
        case bindFailed(code: Int32, operation: String)
        case notOpen

        var errorDescription: String? {
            switch self {
            case .openFailed(let code):
                return "Could not open Insights database (SQLite code \(code))."
            case .prepareFailed(let code, let op):
                return "Insights store: could not prepare '\(op)' (SQLite code \(code))."
            case .stepFailed(let code, let op):
                return "Insights store: '\(op)' failed (SQLite code \(code))."
            case .bindFailed(let code, let op):
                return "Insights store: could not bind '\(op)' (SQLite code \(code))."
            case .notOpen:
                return "Insights store is not open."
            }
        }
    }

    init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw SQLiteError.openFailed(code: sqlite3_errcode(db))
        }
        handle = db
        // WAL: concurrent readers during a writer transaction; durability of
        // committed transactions is what the import contract needs.
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA foreign_keys=ON")
        try execute("PRAGMA synchronous=NORMAL")
    }

    deinit {
        if let handle {
            sqlite3_close_v2(handle)
        }
    }

    static func inMemory() throws -> SQLiteDatabase {
        try SQLiteDatabase(path: ":memory:")
    }

    // MARK: - Execution

    func execute(_ sql: String) throws {
        guard let handle else { throw SQLiteError.notOpen }
        var errMsg: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if let errMsg {
            sqlite3_free(errMsg)
        }
        guard result == SQLITE_OK else {
            throw SQLiteError.stepFailed(code: result, operation: "execute")
        }
    }

    /// Run `body` inside a deferred transaction; rolls back on any thrown
    /// error so a cancelled/interrupted import never leaves partial rows.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - Statement helpers

    final class Statement {
        private var stmt: OpaquePointer?
        private let operation: String
        private weak var db: SQLiteDatabase?

        init?(db: SQLiteDatabase, sql: String, operation: String) {
            guard let handle = db.handle else { return nil }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
                db.notePrepareFailure()
                return nil
            }
            self.stmt = statement
            self.operation = operation
            self.db = db
        }

        deinit {
            if let stmt {
                sqlite3_finalize(stmt)
            }
        }

        // Binds
        func bind(_ index: Int, _ value: String?) {
            sqlite3_bind_text(stmt, Int32(index), value, -1, SQLITE_TRANSIENT)
        }

        func bind(_ index: Int, _ value: Double?) {
            if let value {
                sqlite3_bind_double(stmt, Int32(index), value)
            } else {
                sqlite3_bind_null(stmt, Int32(index))
            }
        }

        func bind(_ index: Int, _ value: Int?) {
            if let value {
                sqlite3_bind_int64(stmt, Int32(index), Int64(value))
            } else {
                sqlite3_bind_null(stmt, Int32(index))
            }
        }

        func bind(_ index: Int, _ value: Date?) {
            if let value {
                sqlite3_bind_double(stmt, Int32(index), value.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, Int32(index))
            }
        }

        func bind(_ index: Int, _ value: Int64?) {
            if let value {
                sqlite3_bind_int64(stmt, Int32(index), value)
            } else {
                sqlite3_bind_null(stmt, Int32(index))
            }
        }

        // Column reads
        func string(_ index: Int) -> String? {
            guard sqlite3_column_type(stmt, Int32(index)) != SQLITE_NULL else { return nil }
            return sqlite3_column_text(stmt, Int32(index)).map { String(cString: $0) }
        }

        func double(_ index: Int) -> Double? {
            guard sqlite3_column_type(stmt, Int32(index)) != SQLITE_NULL else { return nil }
            return sqlite3_column_double(stmt, Int32(index))
        }

        func int(_ index: Int) -> Int? {
            guard sqlite3_column_type(stmt, Int32(index)) != SQLITE_NULL else { return nil }
            return Int(sqlite3_column_int64(stmt, Int32(index)))
        }

        func date(_ index: Int) -> Date? {
            double(index).map { Date(timeIntervalSince1970: $0) }
        }

        /// Step expecting zero or more rows; `row` runs per result row.
        func run(_ row: ((Statement) -> Void)? = nil) throws {
            while true {
                let result = sqlite3_step(stmt)
                switch result {
                case SQLITE_ROW:
                    row?(self)
                case SQLITE_DONE:
                    return
                default:
                    throw SQLiteError.stepFailed(code: result, operation: operation)
                }
            }
        }

        /// Step exactly once; true when a row came back.
        @discardableResult
        func stepOnce() throws -> Bool {
            let result = sqlite3_step(stmt)
            switch result {
            case SQLITE_ROW:
                return true
            case SQLITE_DONE:
                return false
            default:
                throw SQLiteError.stepFailed(code: result, operation: operation)
            }
        }

        func reset() {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
    }

    private func notePrepareFailure() {
        // Reserved for diagnostics; the error path already carries the code.
    }

    func prepare(_ sql: String, operation: String) throws -> Statement {
        guard let handle else { throw SQLiteError.notOpen }
        guard let statement = Statement(db: self, sql: sql, operation: operation) else {
            throw SQLiteError.prepareFailed(code: sqlite3_errcode(handle), operation: operation)
        }
        return statement
    }

    /// User-visible schema version (PRAGMA user_version).
    /// Steps exactly once: PRAGMA result sets yield one row, and reading a
    /// column after stepping to SQLITE_DONE returns zero — `stepOnce` is what
    /// makes this property actually observe the stored version.
    var userVersion: Int {
        get throws {
            let stmt = try prepare("PRAGMA user_version", operation: "readUserVersion")
            if try stmt.stepOnce() {
                return stmt.int(0) ?? 0
            }
            return 0
        }
    }

    func setUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version=\(version)")
    }

    var lastErrorMessage: String? {
        guard let handle else { return nil }
        return sqlite3_errmsg(handle).map { String(cString: $0) }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

extension SQLiteDatabase {
    /// Rows changed by the most recent statement (safe to expose: count only).
    var changes: Int {
        guard let handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }
}
