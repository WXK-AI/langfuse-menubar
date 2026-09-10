import XCTest
@testable import LangfuseMenubar

/// Transport-level regression tests for the September 9, 2026 fix review:
/// section-subset cancellation, fresh-cache legacy capability discovery,
/// secondary-only cached-legacy passes, and the models compatibility fallback.
/// These drive the real `LangfuseAPIClient` through `URLProtocolMock` — no
/// preassembled `SectionedFetchResult` is injected anywhere.
final class LangfuseAPIClientTransportTests: XCTestCase {
    private var session: URLSession!
    private var client: LangfuseAPIClient!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolMock.self]
        session = URLSession(configuration: config)
        client = LangfuseAPIClient(urlSession: session)
        URLProtocolMock.requestHandler = nil
    }

    override func tearDown() {
        URLProtocolMock.requestHandler = nil
        session = nil
        client = nil
        super.tearDown()
    }

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeContext() -> QueryContext {
        QueryContext(
            connectionID: UUID(),
            normalizedHost: "https://example.test",
            publicKey: "pk",
            timeZoneIdentifier: "UTC",
            dayStart: Date(timeIntervalSince1970: 1_699_992_000),
            dayEnd: Date(timeIntervalSince1970: 1_700_078_400),
            credentialRevision: 0
        )
    }

    private func ok(_ request: URLRequest, _ body: String, status: Int = 200, headers: [String: String]? = nil) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
        )
        return (response, Data(body.utf8))
    }

    private func queryJSON(from request: URLRequest) -> String {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return ""
        }
        return components.queryItems?.first(where: { $0.name == "query" })?.value ?? ""
    }

    private func classify(_ request: URLRequest) -> String {
        let q = queryJSON(from: request)
        if q.contains("timeDimension") { return "sparkline" }
        // The enriched models query requests the inputTokens measure; the
        // cost-only compatibility query requests only totalCost.
        if q.contains("providedModelName") && q.contains("inputTokens") { return "models" }
        if q.contains("providedModelName") { return "modelsCostOnly" }
        if q.contains("field") && q.contains("level") && q.contains("dimensions") { return "levels" }
        if q.contains("totalTokens") { return "totals" }
        if q.contains("totalCost") { return "costOnly" }
        return "other"
    }

    private static let totalsBody = #"{"data":[{"sum_totalCost":"1.0","sum_totalTokens":10,"count_count":"1","avg_latency":1,"p95_latency":2}]}"#
    private static let modelsBody = #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"1.5","sum_inputTokens":"10","sum_outputTokens":"5","sum_totalTokens":"15","count_count":"2"}]}"#
    private static let modelsCostOnlyBody = #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"1.5"}]}"#
    private static let levelsBody = #"{"data":[{"level":"ERROR","count_count":"4"}]}"#
    private static let sparklineBody = #"{"data":[{"time_dimension":"2026-09-01T00:00:00.000Z","sum_totalCost":"2.0"}]}"#

    private final class SeenRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func append(_ kind: String) {
            lock.lock()
            items.append(kind)
            lock.unlock()
        }
        var all: [String] {
            lock.lock(); defer { lock.unlock() }
            return items
        }
    }

    private func successServer(seen: SeenRecorder) {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            seen.append(kind)
            switch kind {
            case "totals", "costOnly":
                return try self.ok(request, Self.totalsBody)
            case "models", "modelsCostOnly":
                return try self.ok(request, Self.modelsBody)
            case "levels":
                return try self.ok(request, Self.levelsBody)
            case "sparkline":
                return try self.ok(request, Self.sparklineBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }
    }

    // MARK: - Review item 1: every real section subset succeeds

    /// Fetching any nonempty proper subset of the three secondary sections must
    /// succeed when every actual request succeeds — unrequested sections are
    /// "not requested", not "cancelled".
    func testEverySecondarySectionSubsetSucceeds() async throws {
        let subsets: [[MetricsQuerySection]] = [
            [.models],
            [.levels],
            [.sparkline],
            [.models, .levels],
            [.models, .sparkline],
            [.levels, .sparkline]
        ]
        for subset in subsets {
            let seen = SeenRecorder()
            successServer(seen: seen)
            let result = try await client.fetchMetricsSections(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                context: makeContext(),
                sections: Set(subset),
                now: now
            )
            let requested = Set(subset)
            XCTAssertEqual(
                result.requestedSections,
                requested,
                "subset \(subset): requested sections must be exactly what was asked"
            )
            for section in subset {
                XCTAssertNil(
                    result.outcome(for: section)?.error,
                    "subset \(subset): section \(section) must succeed, got \(String(describing: result.outcome(for: section)?.error))"
                )
            }
            XCTAssertFalse(result.isCancelled, "subset \(subset) must never look cancelled")
        }
    }

    func testTotalsPlusSingleSecondarySubsetSucceeds() async throws {
        for secondary in [MetricsQuerySection.models, .levels, .sparkline] {
            let seen = SeenRecorder()
            successServer(seen: seen)
            let result = try await client.fetchMetricsSections(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                context: makeContext(),
                sections: [.totals, secondary],
                now: now
            )
            XCTAssertNotNil(result.totals, "totals must arrive with \(secondary)")
            XCTAssertNil(result.outcome(for: secondary)?.error)
            XCTAssertNil(result.outcome(for: .totals)?.error)
            XCTAssertFalse(result.isCancelled)
        }
    }

    // MARK: - Review item 2: fresh capability cache / legacy discovery

    /// A fresh (all-unknown) cache must allow the v2 → 404 → legacy probe path:
    /// older self-hosted servers only answer legacy metrics.
    func testFreshCacheDiscoversLegacyMetricsSupport() async throws {
        let cache = CapabilityCache()
        let context = makeContext()

        let lock = NSLock()
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let path = request.url?.path ?? ""
            lock.withLock { paths.append(path) }
            if path == "/api/public/v2/metrics" {
                return try self.ok(request, "missing", status: 404)
            }
            XCTAssertEqual(path, "/api/public/metrics")
            switch self.classify(request) {
            case "totals", "costOnly":
                return try self.ok(request, Self.totalsBody)
            case "models", "modelsCostOnly":
                return try self.ok(request, Self.modelsCostOnlyBody)
            case "levels":
                return try self.ok(request, Self.levelsBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: context,
            sections: Set(MetricsQuerySection.allCases),
            now: now,
            capabilities: cache
        )

        XCTAssertNotNil(result.totals, "legacy server must still serve totals")
        let capturedPaths = lock.withLock { paths }
        XCTAssertEqual(capturedPaths.first, "/api/public/v2/metrics")
        XCTAssertTrue(
            capturedPaths.dropFirst().allSatisfy { $0 == "/api/public/metrics" },
            "after the 404 every subsequent request must target legacy"
        )
        // The cache must have learned both verdicts for future passes.
        XCTAssertTrue(cache.capability(.metricsLegacy, for: context).isUsable(at: now))
    }

    /// Secondary-only pass on a server already cached as legacy-only: the
    /// cached endpoint is used directly — no v2 re-probe, no legacy 404 dance.
    func testSecondaryOnlyOnCachedLegacyServerSkipsV2Probe() async throws {
        let cache = CapabilityCache()
        let context = makeContext()
        // Pre-seed the verdicts the way a successful earlier pass would have.
        cache.markUnsupported(.metricsV2, for: context, at: now)
        cache.markSupported(.metricsLegacy, for: context, at: now)

        let lock = NSLock()
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let path = request.url?.path ?? ""
            lock.withLock { paths.append(path) }
            XCTAssertEqual(path, "/api/public/metrics", "cached legacy verdict must be honored")
            switch self.classify(request) {
            case "models", "modelsCostOnly":
                return try self.ok(request, Self.modelsCostOnlyBody)
            case "levels":
                return try self.ok(request, Self.levelsBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: context,
            sections: [.models, .levels],
            now: now,
            capabilities: cache
        )

        XCTAssertEqual(result.requestedSections, [.models, .levels])
        XCTAssertNil(result.outcome(for: .models)?.error)
        XCTAssertNil(result.outcome(for: .levels)?.error)
        let capturedPaths = lock.withLock { paths }
        XCTAssertEqual(capturedPaths.count, 2, "exactly one request per requested section")
        XCTAssertFalse(capturedPaths.contains("/api/public/v2/metrics"), "no v2 re-probe")
    }

    // MARK: - Review item 5: models compatibility fallback

    /// HTTP 400 on the enriched models query → the compatible cost-only retry
    /// runs, succeeds, and the section becomes a compatibility-degraded success.
    func testModels400FallsBackToCostOnlyQueryAndSucceeds() async throws {
        let lock = NSLock()
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            lock.withLock { seen.append(kind) }
            switch kind {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "models":
                return try self.ok(request, "unsupported measure", status: 400)
            case "modelsCostOnly":
                return try self.ok(request, Self.modelsCostOnlyBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: [.totals, .models],
            now: now
        )

        XCTAssertNil(result.outcome(for: .models)?.error, "fallback must make models succeed")
        XCTAssertEqual(result.topModels?.first?.name, "gpt-4o")
        XCTAssertTrue(result.modelsCompatibilityDegraded)
        XCTAssertTrue(lock.withLock { seen }.contains("modelsCostOnly"), "compatible query issued")
    }

    /// A timeout on the enriched models query must NOT trigger the fallback:
    /// compatibility retry is reserved for the server's unsupported-query answer.
    func testModelsTimeoutDoesNotTriggerCompatibilityFallback() async throws {
        let lock = NSLock()
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            lock.withLock { seen.append(kind) }
            switch kind {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "models":
                throw URLError(.timedOut)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: [.totals, .models],
            now: now
        )

        let outcome = try XCTUnwrap(result.outcome(for: .models))
        XCTAssertNotNil(outcome.error, "timeout must be reported as a failure, not hidden")
        XCTAssertNil(result.topModels)
        XCTAssertFalse(result.modelsCompatibilityDegraded)
        XCTAssertFalse(
            lock.withLock { seen }.contains("modelsCostOnly"),
            "no compatible-query request after a timeout"
        )
    }

    /// Fallback itself rate-limited: the authoritative 429 pause must become
    /// the section outcome instead of the original 400.
    func testModelsFallback429PreservesRateLimitPause() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "models":
                return try self.ok(request, "unsupported", status: 400)
            case "modelsCostOnly":
                return try self.ok(request, "slow down", status: 429, headers: ["Retry-After": "1200"])
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: [.totals, .models],
            now: now
        )

        let outcome = try XCTUnwrap(result.outcome(for: .models))
        guard case .rateLimited(let retryAfter) = try XCTUnwrap(outcome.error) else {
            return XCTFail("Expected rateLimited from the fallback, got \(String(describing: outcome.error))")
        }
        // Retry-After is resolved against wall-clock request time; assert the
        // ~1200 s delta rather than an absolute instant.
        let resume = try XCTUnwrap(retryAfter)
        let delta = resume.timeIntervalSince(Date())
        XCTAssertEqual(delta, 1200, accuracy: 5)
        XCTAssertEqual(outcome.rateLimitedUntil, resume)
        XCTAssertNil(result.topModels)
    }

    /// Fallback cancelled: cancellation propagates out of the whole pass rather
    /// than being recorded as one section's soft failure.
    func testModelsFallbackCancelledPropagatesCancellation() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "models":
                return try self.ok(request, "unsupported", status: 400)
            case "modelsCostOnly":
                throw URLError(.cancelled)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        do {
            _ = try await client.fetchMetricsSections(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                context: makeContext(),
                sections: [.totals, .models],
                now: now
            )
            XCTFail("Expected cancellation to propagate")
        } catch {
            XCTAssertEqual(AppError.map(error), .cancelled)
        }
    }

    // MARK: - Review item 6: malformed secondary payloads

    /// A 2xx body that cannot decode is a failure for that section — the
    /// schedule's `lastSuccess` must never advance over a payload that produced
    /// no value.
    func testMalformedSecondaryPayloadIsFailureNotSuccess() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "models":
                return try self.ok(request, "{not-valid-json")
            case "levels":
                return try self.ok(request, Self.levelsBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: Set(MetricsQuerySection.allCases),
            now: now
        )

        let modelsOutcome = try XCTUnwrap(result.outcome(for: .models))
        XCTAssertNotNil(modelsOutcome.error, "malformed models payload must be a failure")
        XCTAssertNil(result.topModels)
        // Sibling sections are unaffected.
        XCTAssertNil(result.outcome(for: .levels)?.error)
        XCTAssertNil(result.outcome(for: .sparkline)?.error)
    }

    /// Structurally invalid level rows (decode succeeds, health sample does
    /// not) must also fail the section rather than reporting a fresh success.
    func testStructurallyInvalidLevelRowsFailSection() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            case "levels":
                // Rows without a usable count cannot form a health sample.
                return try self.ok(request, #"{"data":[{"level":"DEBUG"}]}"#)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: [.totals, .levels],
            now: now
        )

        let levelsOutcome = try XCTUnwrap(result.outcome(for: .levels))
        XCTAssertNotNil(levelsOutcome.error, "invalid level rows must fail the levels section")
        XCTAssertNil(result.health)
    }

    /// An empty successful response remains a valid success (measured zero /
    /// no rows), distinct from a malformed payload.
    func testEmptySuccessfulSectionDataIsValidSuccess() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.ok(request, Self.totalsBody)
            default:
                return try self.ok(request, #"{"data":[]}"#)
            }
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: Set(MetricsQuerySection.allCases),
            now: now
        )

        XCTAssertNil(result.outcome(for: .models)?.error, "empty data is a valid success")
        XCTAssertEqual(result.topModels, [])
        XCTAssertNil(result.outcome(for: .levels)?.error)
    }

    // MARK: - Review item 3 (transport half): totals 429 stops new bucket work

    /// After a totals 429, the shared metrics bucket is exhausted — no
    /// secondary request may be issued in the same pass.
    func testTotals429StopsSecondaryRequestsInSharedBucket() async throws {
        let lock = NSLock()
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            lock.withLock { seen.append(kind) }
            return try self.ok(request, "slow down", status: 429, headers: ["Retry-After": "600"])
        }

        let result = try await client.fetchMetricsSections(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            context: makeContext(),
            sections: Set(MetricsQuerySection.allCases),
            now: now
        )

        let captured = lock.withLock { seen }
        XCTAssertEqual(captured, ["totals"], "no secondary request after a totals 429")
        let totalsOutcome = try XCTUnwrap(result.outcome(for: .totals))
        guard case .rateLimited = totalsOutcome.error else {
            return XCTFail("Expected totals rateLimited, got \(String(describing: totalsOutcome.error))")
        }
        XCTAssertFalse(result.requestedBreakdown, "no breakdown section outcomes recorded")
    }
}
