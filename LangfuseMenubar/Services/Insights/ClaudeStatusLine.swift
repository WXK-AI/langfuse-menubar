import Foundation

/// Parses [CC] status-line payloads for documented subscription rate-limit
/// fields, feature-detecting rather than gating on a CLI version:
///
/// - `rate_limits.five_hour.used_percentage` / `.resets_at`
/// - `rate_limits.seven_day.used_percentage` / `.resets_at`
///
/// The fields can be absent (before the first API response in a session, or
/// for unsupported account types): absent means "keep last observed", not
/// zero. Unknown future fields are ignored. This parser is read-only and pure
/// — the app never rewrites an existing status-line configuration.
enum ClaudeStatusLineParser {
    /// One parsed rate-limit window observation.
    struct WindowObservation: Equatable, Sendable {
        var id: String
        var label: String
        var usedPercentage: Double?
        var resetsAt: Date?
    }

    struct ParseResult: Equatable, Sendable {
        var fiveHour: WindowObservation?
        var sevenDay: WindowObservation?
        /// True when the payload carried a rate_limits object at all (even an
        /// empty one) — distinguishes "status line has no data yet" from
        /// "status line not configured".
        var sawRateLimits: Bool

        var allWindows: [WindowObservation] {
            [fiveHour, sevenDay].compactMap { $0 }
        }
    }

    enum ParseError: Error, Equatable {
        case notJSON
    }

    /// Parse one status-line JSON payload.
    static func parse(_ data: Data) throws -> ParseResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.notJSON
        }
        return parse(json)
    }

    static func parse(_ json: [String: Any]) -> ParseResult {
        guard let rateLimits = json["rate_limits"] as? [String: Any] else {
            return ParseResult(fiveHour: nil, sevenDay: nil, sawRateLimits: false)
        }
        let fiveHour = window(rateLimits["five_hour"], id: "five_hour", label: "Five hour")
        let sevenDay = window(rateLimits["seven_day"], id: "seven_day", label: "Seven day")
        return ParseResult(fiveHour: fiveHour, sevenDay: sevenDay, sawRateLimits: true)
    }

    private static func window(_ raw: Any?, id: String, label: String) -> WindowObservation? {
        guard let entry = raw as? [String: Any] else { return nil }
        var observation = WindowObservation(id: id, label: label, usedPercentage: nil, resetsAt: nil)
        if let percent = entry["used_percentage"] as? Double, percent.isFinite, percent >= 0 {
            observation.usedPercentage = percent
        } else if let percentString = entry["used_percentage"] as? String,
                  let percent = Double(percentString), percent.isFinite, percent >= 0 {
            observation.usedPercentage = percent
        }
        if let resets = entry["resets_at"] as? String {
            observation.resetsAt = parseDate(resets)
        } else if let seconds = entry["resets_at"] as? Double, seconds > 0 {
            observation.resetsAt = Date(timeIntervalSince1970: seconds)
        }
        // A window entry with neither field is still an observation of the
        // window's existence; absence of fields means last-observed stands.
        return observation
    }

    private static func parseDate(_ raw: String) -> Date? {
        let fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        return plain.date(from: raw)
    }
}

/// Bridges parsed Claude status-line observations into account-scoped quota
/// patches. Quota belongs to the provider account, not the harness: a shared
/// Claude subscription observed through [CC] is one account regardless of how
/// many harnesses use it.
final class ClaudeStatusLineAdapter: InsightsAdapter {
    let sourceId = "claude-code.status-line"

    private let store: InsightsStore
    private let clock: AppClock
    /// Supplies the last status-line payload (nil when no bridge is
    /// configured); the bridge itself is a separate, explicit user setup.
    private let payloadProvider: @Sendable () -> Data?
    private let accountProvider: @Sendable () -> AccountIdentity?

    init(
        store: InsightsStore,
        clock: AppClock = SystemClock(),
        payloadProvider: @escaping @Sendable () -> Data?,
        accountProvider: @escaping @Sendable () -> AccountIdentity?
    ) {
        self.store = store
        self.clock = clock
        self.payloadProvider = payloadProvider
        self.accountProvider = accountProvider
    }

    var isConfigured: Bool {
        payloadProvider() != nil
    }

    func refresh(now: Date) async -> AdapterRefreshResult {
        guard let payload = payloadProvider(), let account = accountProvider() else {
            return AdapterRefreshResult(wroteData: false, failure: nil, registration: nil)
        }
        guard let parsed = try? ClaudeStatusLineParser.parse(payload) else {
            var registration = baseRegistration(account: account)
            registration.connectionState = .unsupported
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: "Status-line payload is not valid JSON"),
                registration: registration
            )
        }

        var registration = baseRegistration(account: account)
        guard parsed.sawRateLimits else {
            // Status line present but no rate-limit data yet (before the
            // first response): keep last observed, report disconnected-ish
            // honestly without inventing values.
            registration.connectionState = .collecting
            return AdapterRefreshResult(wroteData: false, failure: nil, registration: registration)
        }

        let windows = parsed.allWindows.map { observation in
            QuotaWindowPatch(
                id: observation.id,
                label: observation.label,
                durationMinutes: .absent, // the status line does not carry durations
                usedPercent: observation.usedPercentage.map { .set($0) } ?? .absent,
                usedNative: .absent,
                limitNative: .absent,
                resetAt: observation.resetsAt.map { .set($0) } ?? .absent,
                observedAt: now
            )
        }
        do {
            try await store.applyQuotaPatch(QuotaAccountPatch(
                account: account,
                bucketScopeId: "subscription",
                observingSourceId: sourceId,
                state: .available,
                origin: .session,
                observedAt: now,
                staleAfter: now.addingTimeInterval(30 * 60),
                windows: windows
            ))
        } catch {
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: "Local store write failed"),
                registration: nil
            )
        }
        registration.connectionState = .collecting
        registration.lastSuccessAt = now
        return AdapterRefreshResult(wroteData: true, failure: nil, registration: registration)
    }

    private func baseRegistration(account: AccountIdentity?) -> SourceRegistration {
        SourceRegistration(
            sourceId: sourceId,
            displayName: "[CC]",
            harness: HarnessIdentity.claudeCode,
            provider: ProviderIdentity.anthropic,
            account: account,
            connectionState: .disconnected,
            capabilities: [.quotaWindows],
            overlapPolicy: .primary,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: "Quota windows are last-observed in supported sessions; absent fields are unavailable."
        )
    }
}
