import XCTest
@testable import LangfuseMenubar

final class MetricsResponseDecodingTests: XCTestCase {
    func testDecodesStringCost() throws {
        let json = #"{"data":[{"sum_totalCost":"1.42"}]}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertEqual(cost!, 1.42, accuracy: 0.0001)
    }

    func testDecodesNumericCost() throws {
        let json = #"{"data":[{"sum_totalCost":2.5}]}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertEqual(cost!, 2.5, accuracy: 0.0001)
    }

    func testEmptyDataReturnsNil() throws {
        let json = #"{"data":[]}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertNil(cost)
    }

    func testNullDataReturnsNil() throws {
        let json = #"{"data":null}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertNil(cost)
    }

    func testMissingCostFieldReturnsNil() throws {
        let json = #"{"data":[{"count_count":"3"}]}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertNil(cost)
    }

    func testNullCostValueReturnsNil() throws {
        let json = #"{"data":[{"sum_totalCost":null}]}"#
        let data = Data(json.utf8)
        let cost = try MetricsResponseDecoder.extractTodayCost(from: data)
        XCTAssertNil(cost)
    }

    func testMalformedThrows() {
        let bad = Data("not-json".utf8)
        XCTAssertThrowsError(try MetricsResponseDecoder.extractTodayCost(from: bad)) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
        let ok = Data(#"{"not":"valid metrics"}"#.utf8)
        XCTAssertNoThrow(try MetricsResponseDecoder.extractTodayCost(from: ok))
    }

    func testZeroCost() throws {
        let json = #"{"data":[{"sum_totalCost":"0"}]}"#
        let cost = try MetricsResponseDecoder.extractTodayCost(from: Data(json.utf8))
        XCTAssertEqual(cost!, 0, accuracy: 0.0001)
    }
}
