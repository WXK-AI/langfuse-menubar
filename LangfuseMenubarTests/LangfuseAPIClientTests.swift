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

    private func okResponse(for request: URLRequest, body: String, status: Int = 200) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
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
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertEqual(metrics.totalCost!, 1.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalTokens!, 100, accuracy: 0.0001)
        XCTAssertEqual(metrics.errorCount!, 4, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels.count, 1)
        XCTAssertEqual(metrics.topModels[0].name, "gpt-4o")
        XCTAssertTrue(seen.contains("totals"))
        XCTAssertTrue(seen.contains("models"))
        XCTAssertTrue(seen.contains("levels"))
        XCTAssertEqual(Set(seen).count, 3)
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
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertEqual(metrics.totalCost!, 2.0, accuracy: 0.0001)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertEqual(metrics.errorCount!, 1, accuracy: 0.0001)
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
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertEqual(metrics.totalCost!, 0.25, accuracy: 0.0001)
        XCTAssertNil(metrics.errorCount)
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
                now: Date(timeIntervalSince1970: 1_700_000_000)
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
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertEqual(totalsHits, 1)
        XCTAssertEqual(costOnlyHits, 1)
        XCTAssertEqual(metrics.totalCost!, 7.77, accuracy: 0.0001)
        // Cost-only response has no other measures.
        XCTAssertNil(metrics.totalTokens)
        XCTAssertNil(metrics.observationCount)
        XCTAssertNil(metrics.avgLatencyMs)
        XCTAssertNil(metrics.p95LatencyMs)
    }
}
