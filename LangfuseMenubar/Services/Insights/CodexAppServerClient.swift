import Foundation

/// Client for the documented Codex App Server read-only account methods:
/// `account/read`, `account/rateLimits/read`, and `account/usage/read`.
///
/// Boundaries (per the backend brief and PLATFORM_SUPPORT.md):
/// - Read-only account methods only; no inference, no reset-credit
///   consumption, no workspace/email/task methods.
/// - The endpoint is explicitly user-configured (typically a loopback App
///   Server); this client never spawns a process, never extracts the runtime's
///   stored credentials, and treats login/token refresh as the official
///   runtime's job.
/// - Daily usage fields can be null (API-key-only or Bedrock authentication
///   provide no account history): null is unavailable, never zero.
/// - Versioned responses are decoded tolerantly (unknown future fields
///   ignored), and the client reports compatibility rather than guessing.
struct CodexAppServerClient: Sendable {
    enum ClientError: Error, Equatable {
        case notConfigured
        case invalidEndpoint
        /// The server answered, but its response shape is not one this build
        /// understands — the adapter must disable gracefully.
        case incompatibleResponse(String)
        case transport(String)
        case httpStatus(Int)
        case rateLimited(resumeAt: Date?)
        case unauthorized
    }

    struct Configuration: Sendable, Equatable {
        /// Base URL of the user's App Server (loopback by default).
        var baseURL: URL

        /// App Server speaks to a loopback listener; anything else is almost
        /// certainly a misconfiguration.
        var isLoopback: Bool {
            guard let host = baseURL.host else { return false }
            return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        }
    }

    // MARK: - Response models

    /// `account/read`: identity of the authenticated account (may be absent
    /// for API-key sessions).
    struct AccountInfo: Equatable, Sendable {
        var accountID: String?
        var email: String?
        var plan: String?
    }

    /// `account/rateLimits/read`: one native rate-limit window.
    struct RateLimitWindow: Equatable, Sendable {
        var windowID: String
        var label: String
        var usedPercentage: Double?
        var resetsAt: Date?
        var durationMinutes: Int?
        /// Native used/limit when the server exposes them.
        var used: Double?
        var limit: Double?
    }

    /// `account/usage/read`: provider-reported daily account usage buckets;
    /// every field can be null (unavailable ≠ zero).
    struct DailyUsage: Equatable, Sendable {
        var day: String
        var inputTokens: Double?
        var outputTokens: Double?
        var totalTokens: Double?
        var requests: Double?
    }

    private let configuration: Configuration?
    private let session: URLSession

    init(configuration: Configuration?, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    var isConfigured: Bool {
        guard let configuration else { return false }
        return configuration.isLoopback
    }

    // MARK: - Methods

    func readAccount() async throws -> AccountInfo {
        let payload = try await rpc("account/read")
        let account = payload["account"] as? [String: Any] ?? payload
        return AccountInfo(
            accountID: account["id"] as? String ?? account["account_id"] as? String,
            email: nil, // never requested from unrelated fields
            plan: account["plan"] as? String ?? account["subscription"] as? String
        )
    }

    func readRateLimits(now: Date) async throws -> [RateLimitWindow] {
        let payload = try await rpc("account/rateLimits/read")
        guard let rawLimits = payload["rate_limits"] as? [[String: Any]] ?? payload["limits"] as? [[String: Any]] else {
            throw ClientError.incompatibleResponse("No rate_limits array in account/rateLimits/read")
        }
        return rawLimits.compactMap { entry in
            let id = entry["id"] as? String ?? entry["name"] as? String ?? entry["window"] as? String
            guard let id, !id.isEmpty else { return nil }
            return RateLimitWindow(
                windowID: id,
                label: entry["label"] as? String ?? id,
                usedPercentage: doubleValue(entry["used_percentage"] ?? entry["usedPercent"]),
                resetsAt: dateValue(entry["resets_at"] ?? entry["reset_at"], now: now),
                durationMinutes: intValue(entry["duration_minutes"] ?? entry["window_minutes"]),
                used: doubleValue(entry["used"]),
                limit: doubleValue(entry["limit"])
            )
        }
    }

    func readUsage() async throws -> [DailyUsage] {
        let payload = try await rpc("account/usage/read")
        guard let rawDays = payload["daily"] as? [[String: Any]] ?? payload["usage"] as? [[String: Any]] else {
            throw ClientError.incompatibleResponse("No daily array in account/usage/read")
        }
        return rawDays.compactMap { entry in
            guard let day = entry["date"] as? String ?? entry["day"] as? String else { return nil }
            return DailyUsage(
                day: day,
                inputTokens: doubleValue(entry["input_tokens"]),
                outputTokens: doubleValue(entry["output_tokens"]),
                totalTokens: doubleValue(entry["total_tokens"]),
                requests: doubleValue(entry["requests"])
            )
        }
    }

    // MARK: - JSON-RPC transport

    private func rpc(_ method: String) async throws -> [String: Any] {
        guard let configuration, isConfigured else {
            throw ClientError.notConfigured
        }
        var request = URLRequest(url: configuration.baseURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        // JSON-RPC 2.0 envelope; id is a counter (server ignores it for
        // read-only methods).
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": method,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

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
                now: Date()
            )
            throw ClientError.rateLimited(resumeAt: resume)
        default:
            throw ClientError.httpStatus(http.statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.incompatibleResponse("Non-JSON response for \(method)")
        }
        if let error = json["error"] as? [String: Any] {
            // Method not found = this App Server predates the account API.
            let code = error["code"] as? Int ?? -1
            if code == -32601 {
                throw ClientError.incompatibleResponse("Method \(method) not supported by this App Server")
            }
            throw ClientError.incompatibleResponse(error["message"] as? String ?? "rpc error for \(method)")
        }
        guard let result = json["result"] as? [String: Any] else {
            throw ClientError.incompatibleResponse("No result object for \(method)")
        }
        return result
    }

    // MARK: - Tolerant value parsing

    private func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d.isFinite && d >= 0 ? d : nil
        case let i as Int: return Double(i) >= 0 ? Double(i) : nil
        case let s as String: return Double(s).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        default: return nil
        }
    }

    private func intValue(_ any: Any?) -> Int? {
        doubleValue(any).map(Int.init)
    }

    private func dateValue(_ any: Any?, now: Date) -> Date? {
        guard let raw = any as? String, !raw.isEmpty else { return nil }
        let fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: raw) { return date }
        // Seconds-since-epoch form.
        if let seconds = Double(raw), seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}

// MARK: - Insights adapter over the client

/// Bridges Codex account data into the ledger: quota windows as account-
/// scoped patches (native bucket ids preserved, five-hour/seven-day style
/// windows never merged per harness), daily usage as provider day buckets
/// with original bounds. Requires explicit user configuration; while
/// unconfigured the source stays disconnected and nothing is fabricated.
final class CodexInsightsAdapter: InsightsAdapter {
    let sourceId = "codex.app-server"

    private let client: CodexAppServerClient
    private let store: InsightsStore
    private let clock: AppClock
    private let accountProvider: @Sendable () -> AccountIdentity?

    init(
        client: CodexAppServerClient,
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
            let limits = try await client.readRateLimits(now: now)
            var registration = baseRegistration(account: account)
            registration.connectionState = .collecting
            registration.lastSuccessAt = now

            let windowPatches = limits.map { window in
                QuotaWindowPatch(
                    id: window.windowID,
                    label: window.label,
                    durationMinutes: window.durationMinutes.map { .set($0) } ?? .absent,
                    usedPercent: window.usedPercentage.map { .set($0) } ?? .absent,
                    usedNative: window.used.map { .set($0) } ?? .absent,
                    limitNative: window.limit.map { .set($0) } ?? .absent,
                    resetAt: window.resetsAt.map { .set($0) } ?? .absent,
                    observedAt: now
                )
            }
            try await store.applyQuotaPatch(QuotaAccountPatch(
                account: account,
                bucketScopeId: "account",
                observingSourceId: sourceId,
                state: .available,
                origin: .poll,
                observedAt: now,
                staleAfter: now.addingTimeInterval(15 * 60),
                windows: windowPatches
            ))

            // Daily account usage: upsert per reported day (nullable fields
            // stay unavailable, never zero).
            let usage = try await client.readUsage()
            for day in usage {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd"
                guard let date = formatter.date(from: day.day) else { continue }
                let bounds = DateRangeCalculator.localDayBounds(now: date)
                var metrics: [UsageMetricKey: UsageMeasure] = [:]
                func put(_ key: UsageMetricKey, _ value: Double?, unit: UsageUnit) {
                    metrics[key] = UsageMeasure(
                        value: value, unit: unit, basis: .reported,
                        coverage: value != nil ? .complete : .unavailable,
                        sourceId: sourceId, harnessId: HarnessIdentity.codex.id,
                        providerId: ProviderIdentity.openai.id, accountId: account.id,
                        scopeStart: bounds.start, scopeEnd: bounds.end,
                        bucketTimeZoneIdentifier: "UTC", observedAt: now
                    )
                }
                put(.totalTokens, day.totalTokens, unit: .tokens)
                put(.inputTokens, day.inputTokens, unit: .tokens)
                put(.outputTokens, day.outputTokens, unit: .tokens)
                put(.requests, day.requests, unit: .requests)
                try await store.upsertDayBucket(
                    ProviderDayBucket(
                        sourceId: sourceId,
                        accountId: account.id,
                        day: day.day,
                        bucketStart: bounds.start,
                        bucketEnd: bounds.end,
                        bucketTimeZone: "UTC",
                        metrics: metrics,
                        revision: Int(now.timeIntervalSince1970)
                    ),
                    now: now
                )
            }
            registration.collectionStartDay = registration.collectionStartDay ?? usage.first?.day
            return AdapterRefreshResult(wroteData: true, failure: nil, registration: registration)
        } catch let error as CodexAppServerClient.ClientError {
            var registration = baseRegistration(account: accountProvider())
            switch error {
            case .notConfigured:
                return AdapterRefreshResult(wroteData: false, failure: nil, registration: nil)
            case .unauthorized:
                registration.connectionState = .authRequired
            case .rateLimited:
                registration.connectionState = .stale
            case .incompatibleResponse:
                registration.connectionState = .unsupported
            case .transport:
                registration.connectionState = .offline
            case .invalidEndpoint:
                registration.connectionState = .disconnected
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
            displayName: "Codex",
            harness: HarnessIdentity.codex,
            provider: ProviderIdentity.openai,
            account: account,
            connectionState: .disconnected,
            capabilities: [.tokenHistory, .quotaWindows],
            overlapPolicy: .primary,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: nil
        )
    }
}
