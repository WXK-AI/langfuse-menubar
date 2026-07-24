import XCTest
@testable import LangfuseMenubar

final class LangfuseAPIClientTests: XCTestCase {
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

    private func queryJSON(from request: URLRequest) -> String? {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        return components.queryItems?.first(where: { $0.name == "query" })?.value
    }

    private func classify(_ request: URLRequest) -> String {
        let q = queryJSON(from: request) ?? ""
        if q.contains("timeDimension") { return "sparkline" }
        if q.contains("providedModelName") { return "models" }
        // countByLevelQuery encodes dimensions:[{field:level}]
        if q.contains("field") && q.contains("level") && q.contains("dimensions") { return "levels" }
        // Heuristic: multi-metric totals include totalTokens; cost-only fallback does not.
        if q.contains("totalTokens") { return "totals" }
        if q.contains("totalCost") && !q.contains("totalTokens") && !q.contains("providedModelName") {
            return "costOnly"
        }
        return "other"
    }

    private func okResponse(
        for request: URLRequest,
        body: String,
        status: Int = 200,
        headers: [String: String]? = nil
    ) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
        )
        return (response, Data(body.utf8))
    }

    func testFetchDailyMetricsAllSucceed() async throws {
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            seen.append(kind)
            switch kind {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"1.5","sum_totalTokens":100,"count_count":"2","avg_latency":10,"p95_latency":20}]}"#
                )
            case "models":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"1.5"}]}"#
                )
            case "levels":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"level":"ERROR","count_count":"4"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(metrics.totalCost!, 1.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalTokens!, 100, accuracy: 0.0001)
        XCTAssertEqual(metrics.errorCount!, 4, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels.count, 1)
        XCTAssertEqual(metrics.topModels[0].name, "gpt-4o")
        XCTAssertTrue(seen.contains("totals"))
        XCTAssertTrue(seen.contains("models"))
        XCTAssertTrue(seen.contains("levels"))
        XCTAssertTrue(seen.contains("sparkline"))
        XCTAssertEqual(Set(seen).count, 4)
        XCTAssertEqual(metrics.modelsQuerySucceeded, true)
        XCTAssertEqual(metrics.levelsQuerySucceeded, true)
        XCTAssertEqual(metrics.sparklineQuerySucceeded, true)
        XCTAssertNotNil(metrics.breakdownRefreshedAt)
    }

    func testFetchTotalsOnlyIssuesOneRequest() async throws {
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            seen.append(kind)
            return try self.okResponse(
                for: request,
                body: #"{"data":[{"sum_totalCost":"1.0","sum_totalTokens":10,"count_count":"1","avg_latency":1,"p95_latency":2}]}"#
            )
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .totalsOnly
        )

        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen.first, "totals")
        XCTAssertEqual(metrics.totalCost!, 1.0, accuracy: 0.0001)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertNil(metrics.errorCount)
        XCTAssertNil(metrics.breakdownRefreshedAt)
        XCTAssertNil(metrics.modelsQuerySucceeded)
        XCTAssertNil(metrics.levelsQuerySucceeded)
    }

    func testTestConnectionIssuesExactlyOneRequest() async throws {
        var count = 0
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            count += 1
            return try self.okResponse(
                for: request,
                body: #"{"data":[{"sum_totalCost":"0.1","sum_totalTokens":1,"count_count":"1","avg_latency":1,"p95_latency":1}]}"#
            )
        }

        try await client.testConnection(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk"
        )

        XCTAssertEqual(count, 1)
    }

    func testFetchWithBreakdownIssuesThreeRequests() async throws {
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let kind = self.classify(request)
            seen.append(kind)
            return try self.okResponse(for: request, body: #"{"data":[]}"#)
        }

        _ = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(seen.count, 4)
        XCTAssertEqual(Set(seen), Set(["totals", "models", "levels", "sparkline"]))
    }

    func testSparklineQueryOnlyFiresWithBreakdown() async throws {
        var seen: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            seen.append(self.classify(request))
            return try self.okResponse(for: request, body: #"{"data":[]}"#)
        }

        _ = try await client.fetchDailyMetrics(
            host: "https://example.test", publicKey: "pk", secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000), options: .totalsOnly
        )
        XCTAssertFalse(seen.contains("sparkline"))

        seen.removeAll()
        _ = try await client.fetchDailyMetrics(
            host: "https://example.test", publicKey: "pk", secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000), options: .full
        )
        XCTAssertTrue(seen.contains("sparkline"))
    }

    func testSparkline429RethrowsRateLimited() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(for: request, body: #"{"data":[{"sum_totalCost":"1"}]}"#)
            case "sparkline":
                return try self.okResponse(for: request, body: "slow", status: 429, headers: ["Retry-After": "30"])
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test", publicKey: "pk", secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000), options: .full
            )
            XCTFail("Expected throw")
        } catch {
            guard case .rateLimited = AppError.map(error) else {
                return XCTFail("Expected rateLimited, got \(error)")
            }
        }
    }

    func testSparkline500ReturnsTotalsAndLeavesSparklineUnavailable() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(for: request, body: #"{"data":[{"sum_totalCost":"2"}]}"#)
            case "sparkline":
                return try self.okResponse(for: request, body: "failed", status: 500)
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test", publicKey: "pk", secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000), options: .full
        )

        XCTAssertEqual(metrics.totalCost, 2)
        XCTAssertTrue(metrics.sparkline.isEmpty)
        XCTAssertEqual(metrics.sparklineQuerySucceeded, false)
    }

    func testModelsFailureStillReturnsTotals() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"2.0","sum_totalTokens":50,"count_count":"1","avg_latency":5,"p95_latency":9}]}"#
                )
            case "models":
                return try self.okResponse(for: request, body: "fail", status: 500)
            case "levels":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"level":"ERROR","count_count":"1"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(metrics.totalCost!, 2.0, accuracy: 0.0001)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertEqual(metrics.errorCount!, 1, accuracy: 0.0001)
        XCTAssertEqual(metrics.modelsQuerySucceeded, false)
        XCTAssertEqual(metrics.levelsQuerySucceeded, true)
    }

    func testLevelsFailureLeavesErrorCountNil() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"0.25","sum_totalTokens":10,"count_count":"3","avg_latency":1,"p95_latency":2}]}"#
                )
            case "models":
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            case "levels":
                return try self.okResponse(for: request, body: "nope", status: 400)
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(metrics.totalCost!, 0.25, accuracy: 0.0001)
        XCTAssertNil(metrics.errorCount)
        XCTAssertEqual(metrics.modelsQuerySucceeded, true)
        XCTAssertEqual(metrics.levelsQuerySucceeded, false)
    }

    func testInvalidJSONOnTotalsThrowsMalformed() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(for: request, body: "{not-valid")
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000),
                options: .totalsOnly
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .malformedResponse = mapped else {
                return XCTFail("Expected malformedResponse, got \(mapped)")
            }
        }
    }

    func testMultiMetric400FallsBackToCostOnly() async throws {
        var totalsHits = 0
        var costOnlyHits = 0
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                totalsHits += 1
                return try self.okResponse(for: request, body: "unsupported", status: 400)
            case "costOnly":
                costOnlyHits += 1
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"7.77"}]}"#
                )
            case "models", "levels":
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(totalsHits, 1)
        XCTAssertEqual(costOnlyHits, 1)
        XCTAssertEqual(metrics.totalCost!, 7.77, accuracy: 0.0001)
        // Cost-only response has no other measures.
        XCTAssertNil(metrics.totalTokens)
        XCTAssertNil(metrics.observationCount)
        XCTAssertNil(metrics.avgLatencyMs)
        XCTAssertNil(metrics.p95LatencyMs)
        XCTAssertTrue(metrics.compatibilityDegraded)
    }

    func testMetricsV2NotFoundFallsBackToLegacyEndpoint() async throws {
        let lock = NSLock()
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let path = request.url?.path ?? ""
            lock.withLock {
                paths.append(path)
            }

            if path == "/api/public/v2/metrics" {
                return try self.okResponse(for: request, body: "missing", status: 404)
            }

            XCTAssertEqual(path, "/api/public/metrics")
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"4.25","sum_totalTokens":1200,"count_count":"9","avg_latency":125,"p95_latency":400}]}"#
                )
            case "models":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"providedModelName":"local-model","sum_totalCost":"3.5"}]}"#
                )
            case "levels":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"level":"ERROR","count_count":"2"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        let capturedPaths = lock.withLock { paths }
        XCTAssertEqual(capturedPaths.first, "/api/public/v2/metrics")
        XCTAssertEqual(capturedPaths.count, 5)
        XCTAssertEqual(capturedPaths.dropFirst().filter { $0 == "/api/public/metrics" }.count, 4)
        XCTAssertEqual(metrics.totalCost!, 4.25, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalTokens!, 1200, accuracy: 0.0001)
        XCTAssertEqual(metrics.observationCount!, 9, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels.first?.name, "local-model")
        XCTAssertEqual(metrics.errorCount!, 2, accuracy: 0.0001)
        XCTAssertFalse(metrics.compatibilityDegraded)
    }

    func testMetricsUnauthorizedDoesNotTryLegacyEndpoint() async {
        let lock = NSLock()
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            lock.withLock {
                paths.append(request.url?.path ?? "")
            }
            return try self.okResponse(for: request, body: "unauthorized", status: 401)
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000),
                options: .totalsOnly
            )
            XCTFail("Expected throw")
        } catch {
            XCTAssertEqual(AppError.map(error), .unauthorized)
        }

        XCTAssertEqual(lock.withLock { paths }, ["/api/public/v2/metrics"])
    }

    func testLegacyMetricsCanUseCostOnlyCompatibilityFallback() async throws {
        let lock = NSLock()
        var legacyTotalsHits = 0
        var legacyCostOnlyHits = 0
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let path = request.url?.path ?? ""
            if path == "/api/public/v2/metrics" {
                return try self.okResponse(for: request, body: "missing", status: 404)
            }

            switch self.classify(request) {
            case "totals":
                lock.withLock { legacyTotalsHits += 1 }
                return try self.okResponse(for: request, body: "unsupported", status: 400)
            case "costOnly":
                lock.withLock { legacyCostOnlyHits += 1 }
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"6.75"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .totalsOnly
        )

        XCTAssertEqual(lock.withLock { legacyTotalsHits }, 1)
        XCTAssertEqual(lock.withLock { legacyCostOnlyHits }, 1)
        XCTAssertEqual(metrics.totalCost!, 6.75, accuracy: 0.0001)
        XCTAssertTrue(metrics.compatibilityDegraded)
    }

    func testModels429RethrowsRateLimited() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"1.0","sum_totalTokens":10,"count_count":"1","avg_latency":1,"p95_latency":2}]}"#
                )
            case "models":
                return try self.okResponse(
                    for: request,
                    body: "slow",
                    status: 429,
                    headers: ["Retry-After": "30"]
                )
            case "levels":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"level":"ERROR","count_count":"1"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000),
                options: .full
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .rateLimited = mapped else {
                return XCTFail("Expected rateLimited, got \(mapped)")
            }
        }
    }

    func testModels500StillReturnsTotalsWithoutModels() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            switch self.classify(request) {
            case "totals":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"sum_totalCost":"2.0","sum_totalTokens":50,"count_count":"1","avg_latency":5,"p95_latency":9}]}"#
                )
            case "models":
                return try self.okResponse(for: request, body: "fail", status: 500)
            case "levels":
                return try self.okResponse(
                    for: request,
                    body: #"{"data":[{"level":"ERROR","count_count":"1"}]}"#
                )
            default:
                return try self.okResponse(for: request, body: #"{"data":[]}"#)
            }
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .full
        )

        XCTAssertEqual(metrics.totalCost!, 2.0, accuracy: 0.0001)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertEqual(metrics.errorCount!, 1, accuracy: 0.0001)
        XCTAssertEqual(metrics.modelsQuerySucceeded, false)
        XCTAssertEqual(metrics.levelsQuerySucceeded, true)
        XCTAssertNil(metrics.modelsRefreshedAt)
        XCTAssertNotNil(metrics.levelsRefreshedAt)
        XCTAssertFalse(metrics.compatibilityDegraded)
    }

    func test429WithRetryAfterThrowsRateLimited() async {
        let before = Date()
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try self.okResponse(
                for: request,
                body: "slow down",
                status: 429,
                headers: ["Retry-After": "90"]
            )
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000),
                options: .totalsOnly
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .rateLimited(let retryAfter) = mapped else {
                return XCTFail("Expected rateLimited, got \(mapped)")
            }
            let after = Date()
            let resume = try! XCTUnwrap(retryAfter)
            // Resume should be ~90s from request time.
            XCTAssertGreaterThanOrEqual(resume.timeIntervalSince(before), 89)
            XCTAssertLessThanOrEqual(resume.timeIntervalSince(after), 91)
        }
    }

    func test429WithoutRetryAfterUsesDefaultPause() async {
        let before = Date()
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try self.okResponse(for: request, body: "nope", status: 429)
        }

        do {
            _ = try await client.fetchDailyMetrics(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk",
                now: Date(timeIntervalSince1970: 1_700_000_000),
                options: .totalsOnly
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .rateLimited(let retryAfter) = mapped else {
                return XCTFail("Expected rateLimited, got \(mapped)")
            }
            let resume = try! XCTUnwrap(retryAfter)
            let delta = resume.timeIntervalSince(before)
            XCTAssertGreaterThanOrEqual(delta, RetryAfterParser.defaultPause - 2)
            XCTAssertLessThanOrEqual(delta, RetryAfterParser.defaultPause + 2)
        }
    }

    // MARK: - Latest activity (Observations API v2)

    private func isObservationsRequest(_ request: URLRequest) -> Bool {
        request.url?.path.contains("/observations") == true
    }

    func testFetchLatestActivityUsesCoreFieldsAndLimitOne() async throws {
        var capturedURL: URL?
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            XCTAssertTrue(self.isObservationsRequest(request))
            capturedURL = request.url
            return try self.okResponse(
                for: request,
                body: #"""
                {"data":[{"id":"o1","startTime":"2025-01-01T12:00:00.000Z","type":"GENERATION"}]}
                """#
            )
        }

        let activity = try await client.fetchLatestActivity(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk"
        )

        let expected = ObservationsResponseDecoder.parseISO8601("2025-01-01T12:00:00.000Z")
        XCTAssertEqual(activity, expected)

        let url = try XCTUnwrap(capturedURL)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = components.queryItems ?? []
        let fields = items.first(where: { $0.name == "fields" })?.value
        let limit = items.first(where: { $0.name == "limit" })?.value
        let fromStart = items.first(where: { $0.name == "fromStartTime" })?.value
        let toStart = items.first(where: { $0.name == "toStartTime" })?.value
        XCTAssertEqual(fields, "core")
        XCTAssertEqual(limit, "1")
        XCTAssertNotNil(fromStart)
        XCTAssertNotNil(toStart)
        XCTAssertFalse(fromStart!.isEmpty)
        XCTAssertFalse(toStart!.isEmpty)

        // Privacy: must not request io / metadata / prompt / usage / model field packs.
        let raw = url.absoluteString
        XCTAssertFalse(raw.contains("fields=io"))
        XCTAssertFalse(raw.contains("io,"))
        XCTAssertFalse(raw.contains(",io"))
        XCTAssertFalse(raw.contains("metadata"))
        XCTAssertFalse(raw.contains("prompt"))
        XCTAssertFalse(raw.contains("fields=core,") || raw.contains("fields=core%2C"))
        // Absolute path
        XCTAssertTrue(raw.contains("/api/public/v2/observations"))
        XCTAssertTrue(raw.contains("fromStartTime=") || raw.contains("fromStartTime%3D") || items.contains(where: { $0.name == "fromStartTime" }))
        XCTAssertTrue(items.contains(where: { $0.name == "toStartTime" }))
    }

    func testFetchLatestActivityEmptyDataReturnsNil() async throws {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try self.okResponse(for: request, body: #"{"data":[]}"#)
        }

        let activity = try await client.fetchLatestActivity(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk"
        )
        XCTAssertNil(activity)
    }

    func testFetchLatestActivity404ThrowsNotFound() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try self.okResponse(for: request, body: "missing", status: 404)
        }

        do {
            _ = try await client.fetchLatestActivity(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk"
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .notFound = mapped else {
                return XCTFail("Expected notFound, got \(mapped)")
            }
        }
    }

    func testFetchLatestActivityV2NotFoundFallsBackToLegacyEndpoint() async throws {
        let lock = NSLock()
        var capturedURLs: [URL] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let url = try XCTUnwrap(request.url)
            lock.withLock {
                capturedURLs.append(url)
            }
            if url.path == "/api/public/v2/observations" {
                return try self.okResponse(for: request, body: "missing", status: 404)
            }
            XCTAssertEqual(url.path, "/api/public/observations")
            return try self.okResponse(
                for: request,
                body: #"{"data":[{"startTime":"2025-02-03T04:05:06.000Z"}]}"#
            )
        }

        let activity = try await client.fetchLatestActivity(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk"
        )

        XCTAssertEqual(
            activity,
            ObservationsResponseDecoder.parseISO8601("2025-02-03T04:05:06.000Z")
        )
        let urls = lock.withLock { capturedURLs }
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(urls[0].path, "/api/public/v2/observations")
        XCTAssertEqual(urls[1].path, "/api/public/observations")

        let legacyItems = URLComponents(
            url: urls[1],
            resolvingAgainstBaseURL: false
        )?.queryItems ?? []
        XCTAssertNil(legacyItems.first(where: { $0.name == "fields" }))
        XCTAssertEqual(legacyItems.first(where: { $0.name == "limit" })?.value, "1")
        XCTAssertNotNil(legacyItems.first(where: { $0.name == "fromStartTime" })?.value)
        XCTAssertNotNil(legacyItems.first(where: { $0.name == "toStartTime" })?.value)
    }

    func testFetchLatestActivityUnauthorizedDoesNotTryLegacyEndpoint() async {
        let lock = NSLock()
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            lock.withLock {
                paths.append(request.url?.path ?? "")
            }
            return try self.okResponse(for: request, body: "unauthorized", status: 401)
        }

        do {
            _ = try await client.fetchLatestActivity(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk"
            )
            XCTFail("Expected throw")
        } catch {
            XCTAssertEqual(AppError.map(error), .unauthorized)
        }

        XCTAssertEqual(lock.withLock { paths }, ["/api/public/v2/observations"])
    }

    func testFetchLatestActivity429ThrowsRateLimited() async {
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try self.okResponse(
                for: request,
                body: "slow",
                status: 429,
                headers: ["Retry-After": "60"]
            )
        }

        do {
            _ = try await client.fetchLatestActivity(
                host: "https://example.test",
                publicKey: "pk",
                secretKey: "sk"
            )
            XCTFail("Expected throw")
        } catch {
            let mapped = AppError.map(error)
            guard case .rateLimited = mapped else {
                return XCTFail("Expected rateLimited, got \(mapped)")
            }
        }
    }

    func testMetricsFetchUnaffectedByObservationsPath() async throws {
        // fetchDailyMetrics must not call observations; activity is a separate method.
        var paths: [String] = []
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            paths.append(request.url?.path ?? "")
            return try self.okResponse(
                for: request,
                body: #"""
                {"data":[{"sum_totalCost":"1.0","sum_totalTokens":10,"count_count":"1","avg_latency":1,"p95_latency":2}]}
                """#
            )
        }

        let metrics = try await client.fetchDailyMetrics(
            host: "https://example.test",
            publicKey: "pk",
            secretKey: "sk",
            now: Date(timeIntervalSince1970: 1_700_000_000),
            options: .totalsOnly
        )

        XCTAssertEqual(metrics.totalCost!, 1.0, accuracy: 0.0001)
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].contains("/metrics"))
        XCTAssertFalse(paths.contains(where: { $0.contains("/observations") }))
    }

    /// Privacy grep: observations request URL must use fields=core only (no io).
    func testObservationsURLPrivacyNoIOFields() async throws {
        var rawURL = ""
        URLProtocolMock.requestHandler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            rawURL = request.url?.absoluteString ?? ""
            return try self.okResponse(for: request, body: #"{"data":[]}"#)
        }

        _ = try await client.fetchLatestActivity(
            host: "https://cloud.langfuse.com",
            publicKey: "pk",
            secretKey: "sk"
        )

        XCTAssertTrue(rawURL.contains("fields=core"))
        XCTAssertTrue(rawURL.contains("limit=1"))
        XCTAssertTrue(rawURL.contains("fromStartTime=") || rawURL.contains("fromStartTime%3D"))
        XCTAssertTrue(rawURL.contains("toStartTime=") || rawURL.contains("toStartTime%3D"))
        let lowered = rawURL.lowercased()
        XCTAssertFalse(lowered.contains("fields=io"))
        XCTAssertFalse(lowered.contains("fields=core%2cio") || lowered.contains("fields=core,io"))
        XCTAssertFalse(lowered.contains("fields=metadata"))
        XCTAssertFalse(lowered.contains("fields=prompt"))
    }
}
