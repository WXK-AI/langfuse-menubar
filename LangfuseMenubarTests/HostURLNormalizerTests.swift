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

    func testPreservesHTTPOnLocalhost() throws {
        let url = try HostURLNormalizer.normalize("http://localhost:3000")
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.host, "localhost")
        XCTAssertEqual(url.port, 3000)
    }

    func testPreservesHTTPOnLoopbackIPv4() throws {
        let url = try HostURLNormalizer.normalize("http://127.0.0.1:3000")
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.host, "127.0.0.1")
    }

    func testRejectsHTTPOnRemoteHost() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("http://example.com")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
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

    func testRejectsUserInfo() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("https://user:pass@cloud.langfuse.com")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
        XCTAssertThrowsError(try HostURLNormalizer.normalize("https://user@cloud.langfuse.com"))
    }

    func testRejectsQuery() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("https://cloud.langfuse.com?x=1")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
    }

    func testRejectsFragment() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("https://cloud.langfuse.com#section")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
    }

    func testRejectsDotDotPathSegments() {
        XCTAssertThrowsError(try HostURLNormalizer.normalize("https://example.com/foo/../bar")) { error in
            guard let appError = error as? AppError,
                  case .invalidHost = appError else {
                return XCTFail("Expected invalidHost, got \(error)")
            }
        }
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

    func testLegacyMetricsURLJoin() throws {
        let host = try HostURLNormalizer.normalize("http://127.0.0.1:3000/")
        let metrics = HostURLNormalizer.legacyMetricsURL(host: host)
        XCTAssertEqual(metrics.absoluteString, "http://127.0.0.1:3000/api/public/metrics")
    }

    func testLegacyMetricsURLWithBasePath() throws {
        let host = try HostURLNormalizer.normalize("https://example.com/langfuse")
        let metrics = HostURLNormalizer.legacyMetricsURL(host: host)
        XCTAssertEqual(metrics.absoluteString, "https://example.com/langfuse/api/public/metrics")
    }

    func testHttpsHostPathBaseAcceptedAndMetricsURL() throws {
        let host = try HostURLNormalizer.normalize("https://host.example/path/base")
        XCTAssertEqual(host.absoluteString, "https://host.example/path/base")
        let metrics = HostURLNormalizer.metricsURL(host: host)
        XCTAssertEqual(metrics.absoluteString, "https://host.example/path/base/api/public/v2/metrics")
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

    func testLegacyObservationsURLJoin() throws {
        let host = try HostURLNormalizer.normalize("http://localhost:3000/")
        let observations = HostURLNormalizer.legacyObservationsURL(host: host)
        XCTAssertEqual(
            observations.absoluteString,
            "http://localhost:3000/api/public/observations"
        )
    }

    func testLegacyObservationsURLWithBasePath() throws {
        let host = try HostURLNormalizer.normalize("https://example.com/langfuse")
        let observations = HostURLNormalizer.legacyObservationsURL(host: host)
        XCTAssertEqual(
            observations.absoluteString,
            "https://example.com/langfuse/api/public/observations"
        )
    }
}
