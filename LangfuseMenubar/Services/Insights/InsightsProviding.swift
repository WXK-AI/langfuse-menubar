import Foundation

// MARK: - Provider protocol (Kimi K3's mockable UI surface)

/// Errors surfaced to the UI as explicit, retryable state (never silent zeros).
enum InsightsServiceError: Error, Equatable, Sendable {
    /// The query itself is invalid (bad dates, unknown timezone, dup ids).
    case invalidQuery(String)
    /// A fixture/payload decode failed.
    case decodeFailed(String)
    /// The store is unavailable.
    case storeUnavailable(String)
    /// A refresh failed for the listed sources (their data stays last-known).
    case refreshFailed(sourceIds: [String], reason: String)

    var errorDescription: String? {
        switch self {
        case .invalidQuery(let d): return "Invalid insights query: \(d)"
        case .decodeFailed(let d): return "Could not decode insights payload: \(d)"
        case .storeUnavailable(let d): return "Insights store unavailable: \(d)"
        case .refreshFailed(let ids, let reason):
            return "Refresh failed for \(ids.count) source(s): \(reason)"
        }
    }
}

/// The mockable backend surface behind Kimi K3's UI. All returns are
/// production `InsightsSnapshot` / `InsightsQuery` values; provider-specific
/// payloads never cross this boundary.
///
/// `revision` tags query responses: a slower earlier filter request can never
/// replace a later one — implementations publish observations only for the
/// latest observed revision, and callers can drop results whose revision is
/// older than one they already have.
protocol InsightsProviding: Sendable {
    /// Compute the snapshot for a query. Pure read of local data — never
    /// issues network requests.
    func snapshot(for query: InsightsQuery, revision: UInt64) async throws -> InsightsSnapshot
    /// Refresh the given sources (nil = all eligible). Returns when the
    /// refresh pass completes; failures are reported via `lastError` and the
    /// affected sources' states, and previously stored data is kept.
    func refresh(sourceIds: [String]?) async
    /// Observe snapshot publications. Only the latest query revision's
    /// snapshots are delivered.
    func observeSnapshots() -> AsyncStream<InsightsSnapshot>
    /// Stable catalog of connector states (including unsupported/planned ones).
    func connectionStates() async -> [SourceRegistration]
    /// Begin an explicitly user-started connection flow for a source.
    func beginConnectionFlow(sourceId: String) async
    /// Disconnect a source; with `deleteLocalData` also removes everything it
    /// produced from the local store.
    func disconnect(sourceId: String, deleteLocalData: Bool) async throws
    /// Last service-level error, if any (drives the UI's retryable error state).
    func lastError() async -> InsightsServiceError?
}

// MARK: - Adapter protocol

/// One connector's collection behavior. Adapters normalize provider payloads
/// into ledger writes (buckets, quota patches, registrations) — never into
/// presentation types — and report their connection state honestly.
protocol InsightsAdapter: Sendable {
    /// Stable source id this adapter serves.
    var sourceId: String { get }
    /// Whether this adapter can currently collect (configured + authenticated).
    var isConfigured: Bool { get }
    /// One refresh pass: writes into the store, updates the registration.
    /// Must not throw for per-source failures — report via the result.
    func refresh(now: Date) async -> AdapterRefreshResult
}

/// Outcome of one adapter refresh pass.
struct AdapterRefreshResult: Sendable {
    /// Newly written ledger data landed.
    var wroteData: Bool
    /// Failure class for the UI (source state becomes stale/offline).
    var failure: InsightsServiceError?
    /// Registration updates to persist (connection state, last success).
    var registration: SourceRegistration?
}

// MARK: - Revision coordination

/// Tracks the latest query revision; older query results are dropped so a
/// slow earlier filter response can never replace a newer one.
struct QueryRevisionGate: Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0

    /// Returns true when `revision` is current (>= any seen) and records it.
    mutating func accept(_ revision: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if revision >= latest {
            latest = revision
            return true
        }
        return false
    }

    /// Latest revision observed so far.
    var current: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }
}
