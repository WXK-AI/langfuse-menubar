import Foundation

/// Client for the documented Kimi Code local-server usage route:
/// `GET /api/v1/oauth/usage` on an explicitly configured authenticated
/// loopback Kimi Web server.
///
/// Boundaries (PLATFORM_SUPPORT.md):
/// - Loopback hosts only; non-loopback configuration is rejected.
/// - The bearer token stays in memory (or Keychain per an explicit user
///   choice) and is never logged, persisted to the store, or placed in a URL.
/// - Only the usage route is requested — never sessions, snapshots, messages,
///   search, files, shell, or task execution; never a bypass-auth mode.
/// - The API is explicitly experimental: the transport status, the JSON
///   envelope's `code`, and the result's `kind` are all checked; an
///   incompatible response disables the connector rather than being guessed
///   at. Unknown future fields are ignored; nullable fields stay
///   unavailable, never zero. A separate extra-usage wallet is never equated
///   with plan remaining.
struct KimiQuotaClient: Sendable {
    enum ClientError: Error, Equatable {
        case notConfigured
        case nonLoopbackHost
        /// Transport reachable but the envelope/kind is not understood — the
        /// installed server's schema is newer (or different) than this build.
        case incompatibleResponse(String)
        /// Envelope carried an error code.
        case serverError(code: Int, message: String?)
        case transport(String)
        case httpStatus(Int)
        case rateLimited(resumeAt: Date?)
        case unauthorized
    }

    struct Configuration: Sendable, Equatable {
        /// Loopback origin of the user's Kimi Web server, e.g.
        /// http://127.0.0.1:PORT.
        var origin: URL
        /// Bearer token; held in memory by the caller, passed per request.
        var bearerToken: String

        var isLoopback: Bool {
            guard let host = origin.host else { return false }
            return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        }
    }

    // MARK: - Response models

    /// One plan limit row: used/limit with optional reset, all nullable.
    struct LimitRow: Equatable, Sendable {
        var id: String
        var label: String
        var used: Double?
        var limit: Double?
        var resetsAt: Date?
        var usedPercentage: Double?
    }

    /// Parsed usage payload. `kind` identifies the payload family; summary
    /// numbers are nullable. The extra-usage wallet is kept separate and is
    /// never converted into plan remaining.
    struct UsageResult: Equatable, Sendable {
        var kind: String
        var summaryTotalTokens: Double?
        var limits: [LimitRow]
        var extraUsageWalletBalance: Double?
    }

    private let configuration: Configuration?
    private let session: URLSession

    init(configuration: Configuration?, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    var isConfigured: Bool {
        guard let configuration else { return false }
        return configuration.isLoopback && !configuration.bearerToken.isEmpty
    }

    // MARK: - Usage route

    func readUsage(now: Date) async throws -> UsageResult {
        guard let configuration else { throw ClientError.notConfigured }
        guard configuration.isLoopback else { throw ClientError.nonLoopbackHost }

        // Build the usage URL: {origin}/api/v1/oauth/usage, query-free.
        guard var components = URLComponents(url: configuration.origin, resolvingAgainstBaseURL: false) else {
            throw ClientError.notConfigured
        }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/api/v1/oauth/usage"
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            throw ClientError.notConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(configuration.bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw ClientError.transport(urlError.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.transport("Invalid response type")
        }
        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw ClientError.unauthorized
        case 429:
            let resume = RetryAfterParser.effectiveResumeAt(
                headerValue: http.value(forHTTPHeaderField: "Retry-After"),
                now: now
            )
            throw ClientError.rateLimited(resumeAt: resume)
        default:
            throw ClientError.httpStatus(http.statusCode)
        }

        return try Self.decode(data)
    }

    /// Envelope + result decoding, separated for direct unit testing.
    static func decode(_ data: Data) throws -> UsageResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.incompatibleResponse("Non-JSON usage payload")
        }
        // Envelope: `code` must be a success code. Tolerate both a numeric 0
        // and a string "0"/"ok" envelope before declaring incompatibility.
        switch json["code"] {
        case let code as Int where code == 0:
            break
        case let code as String where code == "0" || code.lowercased() == "ok":
            break
        case .none:
            throw ClientError.incompatibleResponse("Usage envelope has no code field")
        case let code as Int:
            throw ClientError.serverError(code: code, message: json["message"] as? String)
        case let code as String:
            throw ClientError.serverError(code: -1, message: "\(code) \(json["message"] as? String ?? "")")
        default:
            throw ClientError.incompatibleResponse("Unrecognized envelope code")
        }

        guard let result = json["data"] as? [String: Any] else {
            throw ClientError.incompatibleResponse("Envelope carries no data object")
        }
        // The result's kind identifies the payload family; unknown kinds are
        // a schema change, not a guess.
        guard let kind = result["kind"] as? String, !kind.isEmpty else {
            throw ClientError.incompatibleResponse("Usage result has no kind")
        }
        guard kind == "usage" || kind.hasPrefix("usage") else {
            throw ClientError.incompatibleResponse("Usage result kind '\(kind)' is not a usage payload")
        }

        var limits: [LimitRow] = []
        if let rawLimits = result["limits"] as? [[String: Any]] {
            limits = rawLimits.compactMap { entry in
                let id = entry["id"] as? String ?? entry["type"] as? String ?? entry["name"] as? String
                guard let id, !id.isEmpty else { return nil }
                var row = LimitRow(
                    id: id,
                    label: entry["label"] as? String ?? id,
                    used: nonNegative(entry["used"]),
                    limit: nonNegative(entry["limit"]),
                    resetsAt: dateValue(entry["resets_at"] ?? entry["reset_at"]),
                    usedPercentage: nil
                )
                // Percentage only from valid finite same-row values with a
                // positive limit — never fabricated from a zero/unknown limit.
                if row.usedPercentage == nil,
                   let used = row.used, let limit = row.limit, limit > 0 {
                    row.usedPercentage = used / limit * 100
                }
                return row
            }
        }

        var wallet: Double?
        if let extra = result["extra_usage"] as? [String: Any] {
            wallet = nonNegative(extra["balance"] ?? extra["remaining"])
        }

        return UsageResult(
            kind: kind,
            summaryTotalTokens: nonNegative(result["total_tokens"] ?? result["summary_total_tokens"]),
            limits: limits,
            extraUsageWalletBalance: wallet
        )
    }

    // MARK: - Tolerant parsing

    private static func nonNegative(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d.isFinite && d >= 0 ? d : nil
        case let i as Int: return Double(i) >= 0 ? Double(i) : nil
        case let s as String: return Double(s).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        default: return nil
        }
    }

    private static func dateValue(_ any: Any?) -> Date? {
        guard let raw = any as? String, !raw.isEmpty else { return nil }
        let fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: raw) { return date }
        if let seconds = Double(raw), seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}

// MARK: - Insights adapter over the client

/// Bridges Kimi quota observations into account-scoped ledger patches. The
/// membership quota is shared across tools/devices/API keys: one account, one
/// bucket scope — never a fresh allowance per harness. Conservative polling
/// is the caller's (scheduler's) concern; this adapter only maps one response.
final class KimiQuotaAdapter: InsightsAdapter {
    let sourceId = "kimi-code.local"

    private let client: KimiQuotaClient
    private let store: InsightsStore
    private let clock: AppClock
    private let accountProvider: @Sendable () -> AccountIdentity?

    init(
        client: KimiQuotaClient,
        store: InsightsStore,
        clock: AppClock = SystemClock(),
        accountProvider: @escaping @Sendable () -> AccountIdentity?
    ) {
        self.client = client
        self.store = store
        self.clock = clock
        self.accountProvider = accountProvider
    }

    var isConfigured: Bool {
        client.isConfigured && accountProvider() != nil
    }

    func refresh(now: Date) async -> AdapterRefreshResult {
        guard isConfigured, let account = accountProvider() else {
            return AdapterRefreshResult(wroteData: false, failure: nil, registration: nil)
        }
        do {
            let usage = try await client.readUsage(now: now)
            let windowPatches = usage.limits.map { row in
                QuotaWindowPatch(
                    id: row.id,
                    label: row.label,
                    durationMinutes: .absent, // not carried by the usage route
                    usedPercent: row.usedPercentage.map { .set($0) } ?? .absent,
                    usedNative: row.used.map { .set($0) } ?? .absent,
                    limitNative: row.limit.map { .set($0) } ?? .absent,
                    resetAt: row.resetsAt.map { .set($0) } ?? .absent,
                    observedAt: now
                )
            }
            // The extra-usage wallet is stored as its own window (native
            // values only, no percentage against plan limits — a wallet is
            // not subscription remaining).
            var allWindows = windowPatches
            if let wallet = usage.extraUsageWalletBalance {
                allWindows.append(QuotaWindowPatch(
                    id: "extra_usage_wallet",
                    label: "Extra usage wallet",
                    durationMinutes: .absent,
                    usedPercent: .absent, // wallet balance is not a percentage
                    usedNative: .set(wallet),
                    limitNative: .absent,
                    resetAt: .absent,
                    observedAt: now
                ))
            }

            try await store.applyQuotaPatch(QuotaAccountPatch(
                account: account,
                bucketScopeId: "membership",
                observingSourceId: sourceId,
                state: .available,
                origin: .poll,
                observedAt: now,
                staleAfter: now.addingTimeInterval(5 * 60),
                windows: allWindows
            ))

            var registration = baseRegistration(account: account)
            registration.connectionState = .collecting
            registration.lastSuccessAt = now
            return AdapterRefreshResult(wroteData: true, failure: nil, registration: registration)
        } catch let error as KimiQuotaClient.ClientError {
            var registration = baseRegistration(account: accountProvider())
            switch error {
            case .notConfigured:
                return AdapterRefreshResult(wroteData: false, failure: nil, registration: nil)
            case .nonLoopbackHost:
                registration.connectionState = .unsupported
            case .unauthorized:
                registration.connectionState = .authRequired
            case .rateLimited:
                registration.connectionState = .stale
            case .incompatibleResponse, .serverError:
                registration.connectionState = .unsupported
            case .transport:
                registration.connectionState = .offline
            case .httpStatus:
                registration.connectionState = .stale
            }
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: String(describing: error)),
                registration: registration
            )
        } catch {
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: error.localizedDescription),
                registration: nil
            )
        }
    }

    private func baseRegistration(account: AccountIdentity?) -> SourceRegistration {
        SourceRegistration(
            sourceId: sourceId,
            displayName: "Kimi Code",
            harness: HarnessIdentity.kimiCode,
            provider: ProviderIdentity.moonshot,
            account: account,
            connectionState: .disconnected,
            capabilities: [.quotaWindows],
            overlapPolicy: .primary,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: "Membership quota is shared across tools and devices."
        )
    }
}
