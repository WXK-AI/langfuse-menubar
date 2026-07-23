import XCTest
@testable import LangfuseMenubar

final class AppErrorMappingTests: XCTestCase {
    func testHTTPStatusMapping() {
        XCTAssertEqual(AppError.mapHTTP(statusCode: 401), .unauthorized)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 403), .forbidden)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 404), .notFound)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 429), .rateLimited)
        XCTAssertEqual(AppError.mapHTTP(statusCode: 500), .httpStatus(500, nil))
    }

    func testURLErrorCancelled() {
        let error = URLError(.cancelled)
        XCTAssertEqual(AppError.mapURLError(error), .cancelled)
    }

    func testURLErrorNetwork() {
        let error = URLError(.notConnectedToInternet)
        if case .network = AppError.mapURLError(error) {
            // ok
        } else {
            XCTFail("Expected network error")
        }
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
        XCTAssertTrue(AppError.rateLimited.errorDescription!.lowercased().contains("rate"))
    }
}
