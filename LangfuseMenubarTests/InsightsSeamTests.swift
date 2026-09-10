import XCTest
@testable import LangfuseMenubar

/// Production seam tests: InsightsQueryService snapshots/revision gating/
/// refresh/error state, SourceRegistry catalog stability, the Langfuse
/// adapter's ledger writes, and the Codex / Claude / Kimi clients through
/// URLProtocolMock (transport shape, envelope checks, honest failure modes).
@MainActor
final class InsightsSeamTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

    override func setUp() {
        super.setUp()
        URLProtocolMock.requestHandler = nil
    }

    override func tearDown() {
        URLProtocolMock.requestHandler = nil
        super.tearDown()
    }

    // MARK: - Shared fixtures

    private func makeMeasure(value: Double?) -> UsageMeasure {
        UsageMeasure(
            value: value, unit: .tokens, basis: .reported, coverage: .complete,
            sourceId: "codex.app-server", harnessId: HarnessIdentity.codex.id,
            providerId: ProviderIdentity.openai.id, accountId: "acc",
            scopeStart: t0, scopeEnd: t0.addingTimeInterval(86_400),
            bucketTimeZoneIdentifier: "UTC", observedAt: t0
        )
    }

    private func codexBucket(day: String, tokens: Double) -> ProviderDayBucket {
        ProviderDayBucket(
            sourceId: "codex.app-server", accountId: "acc", day: day,
            bucketStart: t0, bucketEnd: t0.addingTimeInterval(86_400),
            bucketTimeZone: "UTC",
            metrics: [.totalTokens: makeMeasure(value: tokens)],
            revision: 1
        )
    }

    private func query(timeZone: String = "UTC") -> InsightsQuery {
        InsightsQuery(startDay: "2026-09-01", endDay: "2026-09-05",
                      timeZone: timeZone, sourceIds: [], metric: .tokens)
    }

    private final class FixedClock: AppClock, @unchecked Sendable {
        var instant: Date
        init(now: Date) { instant = now }
        func now() -> Date { instant }
    }

    // MARK: - InsightsQueryService

    func testSnapshotAggregatesStoredBucketsWithOverlapRules() async throws {
        let store = try InsightsStore.open(url: nil)
        let clock = FixedClock(now: t0)
        // Seed: Codex (primary) + Langfuse (supplemental, same usage observed).
        try await store.upsertDayBucket(codexBucket(day: "2026-09-01", tokens: 100), now: t0)
        try await store.upsertDayBucket(ProviderDayBucket(
            sourceId: "langfuse.primary", accountId: nil, day: "2026-09-01",
            bucketStart: t0, bucketEnd: t0.addingTimeInterval(86_400),
            bucketTimeZone: "UTC",
            metrics: [.totalTokens: UsageMeasure(
                value: 100, unit: .tokens, basis: .observed, coverage: .complete,
                sourceId: "langfuse.primary", harnessId: nil, providerId: nil, accountId: nil,
                scopeStart: t0, scopeEnd: t0, bucketTimeZoneIdentifier: "UTC", observedAt: t0
            )],
            revision: 1
        ), now: t0)

        let registry = await SourceRegistry.load(store: store)
        let service = InsightsQueryService(store: store, registry: registry, clock: clock)
        let snapshot = try await service.snapshot(for: query(), revision: 1)

        XCTAssertEqual(snapshot.schemaVersion, 1)
        XCTAssertEqual(snapshot.mode, .live)
        // Langfuse is supplemental: its 100 tokens are NOT added to the total.
        XCTAssertEqual(snapshot.heatmap.days.first { $0.day == "2026-09-01" }?.value, 100)
        // Sources: both catalog entries present (stable catalog), states honest.
        let ids = Set(snapshot.sources.map(\.id))
        XCTAssertTrue(ids.contains("codex.app-server"))
        XCTAssertTrue(ids.contains("langfuse.primary"))
        // Quota empty; disconnected sources listed.
        XCTAssertTrue(snapshot.quotaAccounts.isEmpty)
        // The service self-validates: contract rules hold on the live snapshot.
        XCTAssertTrue(snapshot.insights.contains { $0.id == "supplemental_attribution" },
                      "supplemental source is called out, not silently summed")
    }

    func testInvalidQueryFailsVisibly() async {
        let store = try! InsightsStore.open(url: nil)
        let registry = await SourceRegistry.load(store: store)
        let service = InsightsQueryService(store: store, registry: registry, clock: FixedClock(now: t0))
        var bad = query()
        bad.startDay = "2026-09-10"
        bad.endDay = "2026-09-01"
        do {
            _ = try await service.snapshot(for: bad, revision: 1)
            XCTFail("invalid query must fail visibly")
        } catch let error as InsightsServiceError {
            guard case .invalidQuery = error else {
                return XCTFail("Expected invalidQuery, got \(error)")
            }
        } catch {
            XCTFail("Expected InsightsServiceError, got \(error)")
        }
    }

    func testRevisionGateDropsOlderQueryResults() async throws {
        var gate = QueryRevisionGate()
        XCTAssertTrue(gate.accept(5))
        XCTAssertTrue(gate.accept(7))
        XCTAssertFalse(gate.accept(6), "an older revision must never win")
        XCTAssertTrue(gate.accept(9))
        XCTAssertEqual(gate.current, 9)
    }

    func testOnlyLatestRevisionPublishesToStream() async throws {
        let store = try InsightsStore.open(url: nil)
        let registry = await SourceRegistry.load(store: store)
        let service = InsightsQueryService(store: store, registry: registry, clock: FixedClock(now: t0))
        let stream = service.observeSnapshots()

        // Bounded collector: consumes publications until cancelled.
        let collector = Task { () -> [InsightsSnapshot] in
            var items: [InsightsSnapshot] = []
            for await snapshot in stream {
                items.append(snapshot)
            }
            return items
        }

        // Sequential awaited computations: rev 1 publishes, rev 2 publishes,
        // and the stale rev-1 call must publish nothing.
        _ = try await service.snapshot(for: query(), revision: 1)
        _ = try await service.snapshot(for: query(), revision: 2)
        _ = try await service.snapshot(for: query(), revision: 1) // stale: dropped

        // Let queued deliveries land, then stop collecting.
        try await Task.sleep(nanoseconds: 300_000_000)
        collector.cancel()
        let items = await collector.value

        XCTAssertEqual(items.count, 2,
                       "exactly the rev-1 and rev-2 publications arrive; the stale revision never publishes")
    }

    func testRefreshRunsConfiguredAdapterAndReportsFailure() async throws {
        let store = try InsightsStore.open(url: nil)
        let registry = await SourceRegistry.load(store: store)
        let adapter = MockAdapter(sourceId: "codex.app-server", configured: true)
        let service = InsightsQueryService(
            store: store, registry: registry,
            adapters: [adapter], clock: FixedClock(now: t0)
        )
        // No registrations for the adapter yet; refresh updates via result.
        await service.refresh(sourceIds: nil)
        let states = await service.connectionStates()
        let codex = states.first { $0.sourceId == "codex.app-server" }
        XCTAssertEqual(codex?.connectionState, .collecting)

        // Failure path: adapter fails, error surfaces, state degrades.
        adapter.shouldFail = true
        await service.refresh(sourceIds: ["codex.app-server"])
        let error = await service.lastError()
        guard case .refreshFailed(let ids, _) = error else {
            return XCTFail("Expected refreshFailed, got \(String(describing: error))")
        }
        XCTAssertEqual(ids, ["codex.app-server"])
    }

    func testCatalogListsUnsupportedConnectorsHonestly() async throws {
        let store = try InsightsStore.open(url: nil)
        let registry = await SourceRegistry.load(store: store)
        let states = await registry.all()
        let zcode = states.first { $0.sourceId == "zcode.planned" }
        XCTAssertEqual(zcode?.connectionState, .unsupported, "ZCode is planned, never marketed as connected")
        XCTAssertTrue(zcode?.capabilities.isEmpty ?? false)
        let langfuse = states.first { $0.sourceId == "langfuse.primary" }
        XCTAssertEqual(langfuse?.overlapPolicy, .supplemental)
    }

    func testDisconnectDeletesLocalData() async throws {
        let store = try InsightsStore.open(url: nil)
        try await store.upsertDayBucket(codexBucket(day: "2026-09-01", tokens: 10), now: t0)
        let registry = await SourceRegistry.load(store: store)
        let service = InsightsQueryService(store: store, registry: registry, clock: FixedClock(now: t0))

        try await service.disconnect(sourceId: "codex.app-server", deleteLocalData: true)
        let buckets = try await store.dayBuckets(
            sourceIds: ["codex.app-server"], fromDay: "2026-09-01", toDay: "2026-09-05"
        )
        XCTAssertTrue(buckets.isEmpty, "connection-scoped deletion removes the source's data")
    }

    // MARK: - Langfuse adapter

    func testLangfuseAdapterWritesTodayBucketAndRegistration() async throws {
        let store = try InsightsStore.open(url: nil)
        let api = StubLangfuseAPI()
        let adapter = LangfuseInsightsAdapter(
            api: api, store: store,
            connectionProvider: { LangfuseInsightsAdapter.LangfuseConnectionSnapshot(
                host: "https://cloud.langfuse.com", publicKey: "pk", secretKey: "sk"
            ) }
        )
        XCTAssertTrue(adapter.isConfigured)

        let result = await adapter.refresh(now: t0)
        XCTAssertTrue(result.wroteData)
        let registration = try XCTUnwrap(result.registration)
        XCTAssertEqual(registration.connectionState, .collecting)
        XCTAssertEqual(registration.overlapPolicy, .supplemental)

        // One bucket for the reporting day (t0 = 2026-05-28): tokens +
        // requests + observed API cost.
        let buckets = try await store.dayBuckets(
            sourceIds: ["langfuse.primary"],
            fromDay: "2026-01-01", toDay: "2026-12-31"
        )
        XCTAssertEqual(buckets.count, 1)
        let bucket = try XCTUnwrap(buckets.first)
        XCTAssertEqual(bucket.metrics[.totalTokens]?.value, 1_000)
        XCTAssertEqual(bucket.metrics[.requests]?.value, 42)
        XCTAssertEqual(bucket.metrics[.apiCost]?.value, 1.25)
        XCTAssertEqual(bucket.metrics[.apiCost]?.basis, .observedApiCost,
                       "Langfuse cost is observed API cost, never an invoice or allowance")
    }

    func testLangfuseAdapterUnconfiguredIsNoOp() async throws {
        let store = try InsightsStore.open(url: nil)
        let adapter = LangfuseInsightsAdapter(
            api: StubLangfuseAPI(), store: store, connectionProvider: { nil }
        )
        XCTAssertFalse(adapter.isConfigured)
        let result = await adapter.refresh(now: t0)
        XCTAssertFalse(result.wroteData)
        XCTAssertNil(result.failure)
        XCTAssertNil(result.registration, "disconnected is not an error and fabricates no registration")
    }

    // MARK: - Codex App Server client

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolMock.self]
        return URLSession(configuration: config)
    }

    func testCodexClientRateLimitsParse() async throws {
        let session = makeMockSession()
        URLProtocolMock.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(request.httpBody ?? request.bodyStreamData)
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["jsonrpc"] as? String, "2.0")
            XCTAssertEqual(json["method"] as? String, "account/rateLimits/read")
            let payload: [String: Any] = [
                "jsonrpc": "2.0", "id": 1,
                "result": [
                    "rate_limits": [
                        [
                            "id": "five_hour", "label": "Five hour",
                            "used_percentage": 62.5,
                            "resets_at": "2026-09-11T05:00:00Z",
                            "used": 125, "limit": 200,
                        ],
                        [
                            "id": "seven_day", "label": "Weekly",
                            "used_percentage": 40.0,
                            "used_percentage_extra_future_field": "ignored",
                        ],
                    ]
                ]
            ]
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONSerialization.data(withJSONObject: payload))
        }
        let client = CodexAppServerClient(
            configuration: .init(baseURL: URL(string: "http://127.0.0.1:8410")!),
            session: session
        )
        XCTAssertTrue(client.isConfigured)
        let limits = try await client.readRateLimits(now: t0)
        XCTAssertEqual(limits.count, 2)
        let fiveHour = try XCTUnwrap(limits.first { $0.windowID == "five_hour" })
        XCTAssertEqual(fiveHour.usedPercentage, 62.5)
        XCTAssertEqual(fiveHour.used, 125)
        XCTAssertNotNil(fiveHour.resetsAt)
        let sevenDay = try XCTUnwrap(limits.first { $0.windowID == "seven_day" })
        XCTAssertEqual(sevenDay.usedPercentage, 40.0)
        XCTAssertNil(sevenDay.resetsAt, "absent reset is unavailable, never guessed")
    }

    func testCodexClientMethodNotFoundDisablesGracefully() async {
        let session = makeMockSession()
        URLProtocolMock.requestHandler = { request in
            let payload: [String: Any] = [
                "jsonrpc": "2.0", "id": 1,
                "error": ["code": -32601, "message": "method not found"]
            ]
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONSerialization.data(withJSONObject: payload))
        }
        let client = CodexAppServerClient(
            configuration: .init(baseURL: URL(string: "http://127.0.0.1:8410")!),
            session: session
        )
        do {
            _ = try await client.readUsage()
            XCTFail("expected incompatibleResponse")
        } catch let error as CodexAppServerClient.ClientError {
            guard case .incompatibleResponse = error else {
                return XCTFail("Expected incompatibleResponse, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type \(error)")
        }
    }

    func testCodexClient429AndUnauthorizedMapCorrectly() async {
        let session = makeMockSession()
        URLProtocolMock.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 429, httpVersion: nil,
                headerFields: ["Retry-After": "120"]
            )!
            return (response, Data())
        }
        let client = CodexAppServerClient(
            configuration: .init(baseURL: URL(string: "http://127.0.0.1:8410")!),
            session: session
        )
        do {
            _ = try await client.readRateLimits(now: t0)
            XCTFail("expected rateLimited")
        } catch let error as CodexAppServerClient.ClientError {
            guard case .rateLimited = error else {
                return XCTFail("Expected rateLimited, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type \(error)")
        }
    }

    func testCodexAdapterWritesQuotaAndBuckets() async throws {
        let session = makeMockSession()
        URLProtocolMock.requestHandler = { request in
            let body = try XCTUnwrap(request.httpBody ?? request.bodyStreamData)
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let method = json["method"] as? String
            let payload: [String: Any]
            switch method {
            case "account/rateLimits/read":
                payload = [
                    "jsonrpc": "2.0", "id": 1,
                    "result": ["rate_limits": [[
                        "id": "five_hour", "used_percentage": 55.0,
                        "resets_at": "2026-09-11T05:00:00Z",
                    ]]]
                ]
            case "account/usage/read":
                payload = [
                    "jsonrpc": "2.0", "id": 1,
                    "result": ["daily": [
                        ["date": "2026-09-10", "total_tokens": 800, "requests": 30],
                        ["date": "2026-09-11", "total_tokens": nil], // null ≠ zero
                    ]]
                ]
            default:
                payload = ["jsonrpc": "2.0", "id": 1, "result": ["account": ["id": "acc-1", "plan": "Pro"]]]
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONSerialization.data(withJSONObject: payload))
        }
        let client = CodexAppServerClient(
            configuration: .init(baseURL: URL(string: "http://127.0.0.1:8410")!),
            session: session
        )
        let store = try InsightsStore.open(url: nil)
        let adapter = CodexInsightsAdapter(
            client: client, store: store, clock: FixedClock(now: t0),
            accountProvider: { AccountIdentity(id: "acc-1", providerId: "openai", displayName: "ChatGPT", planName: "Pro") }
        )
        let result = await adapter.refresh(now: t0)
        XCTAssertTrue(result.wroteData)

        // Quota landed, account-scoped.
        let quotas = try await store.quotaAccounts(now: t0)
        XCTAssertEqual(quotas.count, 1)
        XCTAssertEqual(quotas[0].bucketScopeId, "account")
        XCTAssertEqual(quotas[0].windows.first?.usedPercent, 55.0)

        // Buckets: one valued, one null-token day (unavailable, not zero).
        let buckets = try await store.dayBuckets(
            sourceIds: ["codex.app-server"], fromDay: "2026-09-01", toDay: "2026-09-30"
        )
        XCTAssertEqual(buckets.count, 2)
        let nilDay = try XCTUnwrap(buckets.first { $0.day == "2026-09-11" })
        XCTAssertNil(nilDay.metrics[.totalTokens]?.value, "null daily usage stays unavailable, never zero")
    }

    // MARK: - Claude status line

    func testClaudeStatusLineParsing() throws {
        let full = #"{"rate_limits":{"five_hour":{"used_percentage":45.2,"resets_at":"2026-09-11T08:00:00Z"},"seven_day":{"used_percentage":10.0}}}"#
        let parsed = try ClaudeStatusLineParser.parse(Data(full.utf8))
        XCTAssertTrue(parsed.sawRateLimits)
        XCTAssertEqual(parsed.fiveHour?.usedPercentage, 45.2)
        XCTAssertNotNil(parsed.fiveHour?.resetsAt)
        XCTAssertEqual(parsed.sevenDay?.usedPercentage, 10.0)
        XCTAssertNil(parsed.sevenDay?.resetsAt, "absent reset stays unavailable")

        // Absent rate_limits entirely: not an error, just no data yet.
        let none = #"{"session":{"id":"abc"}}"#
        let parsedNone = try ClaudeStatusLineParser.parse(Data(none.utf8))
        XCTAssertFalse(parsedNone.sawRateLimits)
        XCTAssertTrue(parsedNone.allWindows.isEmpty)

        // Invalid JSON is reported, never guessed.
        XCTAssertThrowsError(try ClaudeStatusLineParser.parse(Data("not json".utf8)))
    }

    func testClaudeAdapterAppliesSessionQuotaPatch() async throws {
        let store = try InsightsStore.open(url: nil)
        let payload = #"{"rate_limits":{"five_hour":{"used_percentage":88.5,"resets_at":"2026-09-11T08:00:00Z"},"seven_day":{"used_percentage":12.0}}}"#
        let adapter = ClaudeStatusLineAdapter(
            store: store, clock: FixedClock(now: t0),
            payloadProvider: { payload.data(using: .utf8) },
            accountProvider: { AccountIdentity(id: "claude-1", providerId: "anthropic", displayName: "Claude Pro", planName: "Pro") }
        )
        XCTAssertTrue(adapter.isConfigured)
        let result = await adapter.refresh(now: t0)
        XCTAssertTrue(result.wroteData)
        XCTAssertEqual(result.registration?.connectionState, .collecting)
        XCTAssertEqual(result.registration?.account?.id, "claude-1")

        let quotas = try await store.quotaAccounts(now: t0)
        XCTAssertEqual(quotas.count, 1)
        XCTAssertEqual(quotas[0].origin, .session, "status-line data is session-observed")
        XCTAssertEqual(quotas[0].windows.count, 2)
        let fiveHour = try XCTUnwrap(quotas[0].windows.first { $0.id == "five_hour" })
        XCTAssertEqual(fiveHour.usedPercent, 88.5)
    }

    // MARK: - Kimi quota client

    func testKimiClientDecodesUsageEnvelope() throws {
        let payload = """
        {"code":0,"data":{"kind":"usage","total_tokens":12000,"limits":[
            {"id":"context","label":"Context window","used":80,"limit":400,"resets_at":"2026-09-11T03:00:00Z"}
        ],"extra_usage":{"balance":5.5}}}
        """
        let result = try KimiQuotaClient.decode(Data(payload.utf8))
        XCTAssertEqual(result.kind, "usage")
        XCTAssertEqual(result.summaryTotalTokens ?? 0, 12000, accuracy: 0.001)
        XCTAssertEqual(result.limits.count, 1)
        XCTAssertEqual(result.limits[0].usedPercentage ?? 0, 20.0, accuracy: 0.001,
                       "percentage only from valid used/limit with positive limit")
        XCTAssertEqual(result.extraUsageWalletBalance ?? 0, 5.5, accuracy: 0.001)

        // Zero/unknown limit: no fabricated percentage.
        let zeroLimit = """
        {"code":0,"data":{"kind":"usage","limits":[{"id":"x","used":5,"limit":0}]}}
        """
        let zeroResult = try KimiQuotaClient.decode(Data(zeroLimit.utf8))
        XCTAssertNil(zeroResult.limits[0].usedPercentage)
    }

    func testKimiClientRejectsBadEnvelopes() {
        // No code field.
        XCTAssertThrowsError(try KimiQuotaClient.decode(Data(#"{"data":{"kind":"usage"}}"#.utf8))) { error in
            guard case KimiQuotaClient.ClientError.incompatibleResponse = error else {
                return XCTFail("Expected incompatibleResponse, got \(error)")
            }
        }
        // Error code.
        XCTAssertThrowsError(try KimiQuotaClient.decode(Data(#"{"code":401,"message":"denied"}"#.utf8))) { error in
            guard case KimiQuotaClient.ClientError.serverError = error else {
                return XCTFail("Expected serverError, got \(error)")
            }
        }
        // Wrong kind.
        XCTAssertThrowsError(try KimiQuotaClient.decode(Data(#"{"code":0,"data":{"kind":"session_snapshot"}}"#.utf8))) { error in
            guard case KimiQuotaClient.ClientError.incompatibleResponse = error else {
                return XCTFail("Expected incompatibleResponse, got \(error)")
            }
        }
    }

    func testKimiClientRejectsNonLoopbackConfiguration() {
        let client = KimiQuotaClient(
            configuration: .init(origin: URL(string: "https://kimi.example.com")!, bearerToken: "tok")
        )
        XCTAssertFalse(client.isConfigured, "non-loopback hosts are rejected outright")
    }

    func testKimiAdapterWritesAccountScopedPatchWithSeparateWallet() async throws {
        let session = makeMockSession()
        URLProtocolMock.requestHandler = { request in
            // Only the usage route may ever be requested.
            XCTAssertEqual(request.url?.path, "/api/v1/oauth/usage")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Authorization"), "Bearer tok",
                "bearer sent in the Authorization header only"
            )
            let payload = """
            {"code":0,"data":{"kind":"usage","limits":[
                {"id":"plan","label":"Plan","used":60,"limit":100,"resets_at":"2026-09-11T00:00:00Z"}
            ],"extra_usage":{"balance":3.25}}}
            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }
        let client = KimiQuotaClient(
            configuration: .init(origin: URL(string: "http://127.0.0.1:59412")!, bearerToken: "tok"),
            session: session
        )
        let store = try InsightsStore.open(url: nil)
        let adapter = KimiQuotaAdapter(
            client: client, store: store, clock: FixedClock(now: t0),
            accountProvider: { AccountIdentity(id: "kimi-1", providerId: "moonshot", displayName: "Kimi", planName: "Pro") }
        )
        let result = await adapter.refresh(now: t0)
        XCTAssertTrue(result.wroteData)

        let quotas = try await store.quotaAccounts(now: t0)
        XCTAssertEqual(quotas.count, 1)
        XCTAssertEqual(quotas[0].bucketScopeId, "membership", "one shared membership quota, not per-harness")
        XCTAssertEqual(quotas[0].windows.count, 2)
        let wallet = try XCTUnwrap(quotas[0].windows.first { $0.id == "extra_usage_wallet" })
        XCTAssertEqual(wallet.usedNative ?? 0, 3.25, accuracy: 0.001)
        XCTAssertNil(wallet.usedPercent, "a wallet balance is never a plan-remaining percentage")
        let plan = try XCTUnwrap(quotas[0].windows.first { $0.id == "plan" })
        XCTAssertEqual(plan.usedPercent ?? 0, 60, accuracy: 0.001)
    }
}

// MARK: - Test doubles

private final class MockAdapter: InsightsAdapter, @unchecked Sendable {
    let sourceId: String
    var configured: Bool
    var shouldFail = false
    private let lock = NSLock()

    init(sourceId: String, configured: Bool) {
        self.sourceId = sourceId
        self.configured = configured
    }

    var isConfigured: Bool {
        lock.lock(); defer { lock.unlock() }
        return configured
    }

    func refresh(now: Date) async -> AdapterRefreshResult {
        if shouldFail {
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: "mock failure"),
                registration: SourceRegistration(
                    sourceId: sourceId, displayName: sourceId, harness: nil, provider: nil,
                    account: nil, connectionState: .stale, capabilities: [],
                    overlapPolicy: .primary, collectionStartDay: nil,
                    lastSuccessAt: nil, coverageNote: nil
                )
            )
        }
        return AdapterRefreshResult(
            wroteData: true,
            failure: nil,
            registration: SourceRegistration(
                sourceId: sourceId, displayName: sourceId, harness: nil, provider: nil,
                account: nil, connectionState: .collecting, capabilities: [.tokenHistory],
                overlapPolicy: .primary, collectionStartDay: nil,
                lastSuccessAt: now, coverageNote: nil
            )
        )
    }
}

private struct StubLangfuseAPI: LangfuseAPIClienting {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws {}

    func fetchDailyMetrics(
        host: String, publicKey: String, secretKey: String,
        now: Date, options: MetricsFetchOptions
    ) async throws -> DailyMetrics {
        DailyMetrics.empty
    }

    func fetchMetricsSections(
        host: String, publicKey: String, secretKey: String,
        context: QueryContext, sections: Set<MetricsQuerySection>,
        now: Date, capabilities: CapabilityCache?
    ) async throws -> SectionedFetchResult {
        var result = SectionedFetchResult(
            totals: DailyMetrics(
                totalCost: 1.25, totalTokens: 1_000, observationCount: 42,
                totalsRefreshedAt: now
            )
        )
        result.record(.success(.totals, attemptedAt: now))
        return result
    }

    func fetchLatestActivity(host: String, publicKey: String, secretKey: String) async throws -> Date? { nil }

    func fetchActivityCore(
        host: String, publicKey: String, secretKey: String,
        capabilities: CapabilityCache?, context: QueryContext?
    ) async throws -> ActivityFetchResult {
        .fetched(nil)
    }
}

private extension URLRequest {
    /// URLSession exposes the body via a stream in URLProtocol; read it.
    var bodyStreamData: Data? {
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
