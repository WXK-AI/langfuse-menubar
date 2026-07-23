import XCTest
@testable import LangfuseMenubar

final class HostURLNormalizerTests: XCTestCase {
    func testTrimsWhitespaceAndAddsHTTPS() throws {
        let url = try HostURLNormalizer.normalize("  cloud.langfuse.com  ")
        XCTAssertEqual(url.absoluteString, "https://cloud.langfuse.com")
    }

    func testStripsTrailingSlashes() throws {
        let url = try HostURLNormalizer.normalize("https://cloud.langfuse.com///")
        XCTAssertEqual(url.absoluteString, "https://cloud.langfuse.com")
    }

    func testPreservesHTTP() throws {
        let url = try HostURLNormalizer.normalize("http://localhost:3000")
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.host, "localhost")
        XCTAssertEqual(url.port, 3000)
    }

    func testRejectsNonHTTPSchemes() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("ftp://example.com")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
    }

    func testRejectsEmpty() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("   "))
    }

    func testMetricsURLJoin() throws {
        let host = try HostURLNormalizer.normalize("https://us.cloud.langfuse.com/")
        let metrics = HostURLNormalizer.metricsURL(host: host)
        XCTAssertEqual(metrics.absoluteString, "https://us.cloud.langfuse.com/api/public/v2/metrics")
    }

    func testMetricsURLWithBasePath() throws {
        let host = try HostURLNormalizer.normalize("https://example.com/langfuse")
        let metrics = HostURLNormalizer.metricsURL(host: host)
        XCTAssertEqual(metrics.absoluteString, "https://example.com/langfuse/api/public/v2/metrics")
    }

    func testObservationsURLJoin() throws {
        let host = try HostURLNormalizer.normalize("https://us.cloud.langfuse.com/")
        let observations = HostURLNormalizer.observationsURL(host: host)
        XCTAssertEqual(
            observations.absoluteString,
            "https://us.cloud.langfuse.com/api/public/v2/observations"
        )
    }

    func testObservationsURLWithBasePath() throws {
        let host = try HostURLNormalizer.normalize("https://example.com/langfuse")
        let observations = HostURLNormalizer.observationsURL(host: host)
        XCTAssertEqual(
            observations.absoluteString,
            "https://example.com/langfuse/api/public/v2/observations"
        )
    }
}
