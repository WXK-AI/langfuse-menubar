import XCTest
@testable import LangfuseMenubar

final class AppErrorMappingTests: XCTestCase {
    func testHTTPStatusMapping() {
        XCTAssertEqual(AppError.mapHTTP(statusCode: 401), .unauthorized)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 403), .forbidden)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 404), .notFound)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 429), .rateLimited(retryAfter: nil))
        XCTAssertEqual(AppError.mapHTTP(statusCode: 500), .httpStatus(500, nil))
    }

    func testHTTP429WithRetryAfter() {
        let resume = Date(timeIntervalSince1970: 1_700_000_100)
        let error = AppError.mapHTTP(statusCode: 429, retryAfter: resume)
        XCTAssertEqual(error, .rateLimited(retryAfter: resume))
    }

    func testURLErrorCancelled() {
        let error = URLError(.cancelled)
        XCTAssertEqual(AppError.mapURLError(error), .cancelled)
    }

    func testURLErrorOfflineMapping() {
        XCTAssertEqual(AppError.mapURLError(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(AppError.mapURLError(URLError(.networkConnectionLost)), .offline)
        XCTAssertEqual(AppError.mapURLError(URLError(.cannotFindHost)), .offline)
        XCTAssertEqual(AppError.mapURLError(URLError(.dnsLookupFailed)), .offline)
        XCTAssertEqual(AppError.mapURLError(URLError(.dataNotAllowed)), .offline)
        XCTAssertTrue(AppError.offline.isOfflineLike)
        XCTAssertTrue(AppError.isOfflineLikeURLErrorCode(.notConnectedToInternet))
        XCTAssertFalse(AppError.isOfflineLikeURLErrorCode(.timedOut))
    }

    func testURLErrorNetwork() {
        let error = URLError(.timedOut)
        if case .network = AppError.mapURLError(error) {
            // ok
        } else {
            XCTFail("Expected network error for timedOut")
        }
    }

    func testOfflineErrorDescription() {
        XCTAssertTrue(AppError.offline.errorDescription!.lowercased().contains("offline"))
    }

    func testConnectionStatusOfflineLabelAndSymbol() {
        XCTAssertEqual(ConnectionStatus.offline.label, "Offline")
        XCTAssertEqual(ConnectionStatus.offline.systemImage, "wifi.slash")
        XCTAssertEqual(ConnectionStatus.ok.label, "Connected")
        XCTAssertTrue(ConnectionStatus.rateLimited(until: Date()).label.lowercased().contains("rate"))
    }

    func testMapPreservesAppError() {
        let original = AppError.missingCredentials
        XCTAssertEqual(AppError.map(original), .missingCredentials)
    }

    func testMapDecodingError() {
        do {
            _ = try JSONDecoder().decode([String].self, from: Data("{}".utf8))
            XCTFail("expected throw")
        } catch {
            let mapped = AppError.map(error)
            if case .malformedResponse = mapped {
                // ok
            } else {
                XCTFail("Expected malformedResponse, got \(mapped)")
            }
        }
    }

    func testErrorDescriptionsAreHumanReadable() {
        XCTAssertFalse(AppError.unauthorized.errorDescription!.isEmpty)
        XCTAssertFalse(AppError.notFound.errorDescription!.isEmpty)
        XCTAssertTrue(
            AppError.rateLimited(retryAfter: nil).errorDescription!.lowercased().contains("rate")
        )
        XCTAssertTrue(
            AppError.launchAtLogin("nope").errorDescription!.contains("Launch at Login")
        )
    }

    func testRetryAfterDeltaSeconds() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let resume = RetryAfterParser.resumeDate(from: "120", now: now)
        XCTAssertEqual(resume, now.addingTimeInterval(120))
    }

    func testRetryAfterHTTPDate() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Wed, 15 Nov 2023 00:00:00 GMT
        let resume = RetryAfterParser.resumeDate(
            from: "Wed, 15 Nov 2023 00:00:00 GMT",
            now: now
        )
        XCTAssertNotNil(resume)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: resume!)
        XCTAssertEqual(comps.year, 2023)
        XCTAssertEqual(comps.month, 11)
        XCTAssertEqual(comps.day, 15)
    }

    func testRetryAfterMissingUsesDefaultPause() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let resume = RetryAfterParser.effectiveResumeAt(headerValue: nil, now: now)
        XCTAssertEqual(resume, now.addingTimeInterval(RetryAfterParser.defaultPause))
        XCTAssertEqual(RetryAfterParser.defaultPause, 15 * 60)
    }

    func testRetryAfterGarbageFallsBackToDefault() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(RetryAfterParser.resumeDate(from: "not-a-date", now: now))
        let effective = RetryAfterParser.effectiveResumeAt(headerValue: "not-a-date", now: now)
        XCTAssertEqual(effective, now.addingTimeInterval(RetryAfterParser.defaultPause))
    }

    func testRateLimitedEquatableWithAssociatedValue() {
        let a = Date(timeIntervalSince1970: 100)
        let b = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(
            AppError.rateLimited(retryAfter: a),
            AppError.rateLimited(retryAfter: a)
        )
        XCTAssertNotEqual(
            AppError.rateLimited(retryAfter: a),
            AppError.rateLimited(retryAfter: b)
        )
        XCTAssertNotEqual(
            AppError.rateLimited(retryAfter: a),
            AppError.rateLimited(retryAfter: nil)
        )
    }
}
