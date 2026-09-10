import Foundation

/// Identity + time scope of a metrics query session. Snapshots, pauses, alerts,
/// and cached capabilities are only merged or reused within a compatible context,
/// so one connection/day can never display another's data.
struct QueryContext: Equatable, Sendable {
    /// Stable connection identity (Keychain account scope; changes on save).
    let connectionID: UUID
    /// Normalized host (`https://host[:port][/basepath]`, no trailing slash).
    let normalizedHost: String
    /// Public API key — an identifier, never the secret.
    let publicKey: String
    /// Reporting time zone identifier (e.g. "Asia/Kuala_Lumpur").
    let timeZoneIdentifier: String
    /// Local reporting-day bounds `[start, end)` for this context.
    let dayStart: Date
    let dayEnd: Date
    /// Bumped on every save that changes connection identity or credentials.
    let credentialRevision: UInt64

    init(
        connectionID: UUID,
        normalizedHost: String,
        publicKey: String,
        timeZoneIdentifier: String,
        dayStart: Date,
        dayEnd: Date,
        credentialRevision: UInt64
    ) {
        self.connectionID = connectionID
        self.normalizedHost = normalizedHost
        self.publicKey = publicKey
        self.timeZoneIdentifier = timeZoneIdentifier
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.credentialRevision = credentialRevision
    }

    /// Build a context from connection settings at a moment in time.
    /// An un-normalizable host still yields a context (trimmed raw string) so
    /// identity comparison keeps working before validation errors surface.
    init(
        connection: ConnectionConfig,
        credentialRevision: UInt64,
        now: Date,
        calendar: Calendar = .current
    ) {
        let host: String
        if let normalized = try? HostURLNormalizer.normalize(connection.hostString) {
            host = normalized.absoluteString
        } else {
            host = connection.hostString.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let bounds = DateRangeCalculator.localDayBounds(now: now, calendar: calendar)
        self.init(
            connectionID: connection.id,
            normalizedHost: host,
            publicKey: connection.publicKey.trimmingCharacters(in: .whitespacesAndNewlines),
            timeZoneIdentifier: calendar.timeZone.identifier,
            dayStart: bounds.start,
            dayEnd: bounds.end,
            credentialRevision: credentialRevision
        )
    }

    /// Same connection + same reporting day: data sections may merge.
    func isCompatible(with other: QueryContext) -> Bool {
        connectionID == other.connectionID
            && normalizedHost == other.normalizedHost
            && publicKey == other.publicKey
            && timeZoneIdentifier == other.timeZoneIdentifier
            && dayStart == other.dayStart
            && credentialRevision == other.credentialRevision
    }

    /// Same connection regardless of reporting day (the day rolled over).
    func isSameConnection(as other: QueryContext) -> Bool {
        connectionID == other.connectionID
            && normalizedHost == other.normalizedHost
            && publicKey == other.publicKey
            && credentialRevision == other.credentialRevision
    }
}
