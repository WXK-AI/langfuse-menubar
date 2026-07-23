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

    func testNullDataThrows() {
        let json = #"{"data":null}"#
        let data = Data(json.utf8)
        XCTAssertThrowsError(try MetricsResponseDecoder.extractTodayCost(from: data)) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testMissingDataKeyThrows() {
        let data = Data(#"{"not":"valid metrics"}"#.utf8)
        XCTAssertThrowsError(try MetricsResponseDecoder.extractTodayCost(from: data)) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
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
        XCTAssertThrowsError(try MetricsResponseDecoder.extractTodayCost(from: ok)) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse for missing data key, got \(error)")
            }
        }
    }

    func testNonObjectRowThrows() {
        let json = #"{"data":[1,2,3]}"#
        XCTAssertThrowsError(try MetricsResponseDecoder.decode(Data(json.utf8))) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testUnsupportedFlexibleValueTypeThrows() {
        // Boolean is not null/number/string.
        let json = #"{"data":[{"sum_totalCost":true}]}"#
        XCTAssertThrowsError(try MetricsResponseDecoder.decode(Data(json.utf8))) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testZeroCost() throws {
        let json = #"{"data":[{"sum_totalCost":"0"}]}"#
        let cost = try MetricsResponseDecoder.extractTodayCost(from: Data(json.utf8))
        XCTAssertEqual(cost!, 0, accuracy: 0.0001)
    }

    func testDecodesMultiMetricRow() throws {
        let json = #"{"data":[{"sum_totalCost":"1.42","sum_totalTokens":12400,"count_count":"37","avg_latency":412.5,"p95_latency":"980"}]}"#
        let response = try MetricsResponseDecoder.decode(Data(json.utf8))
        let row = try XCTUnwrap(response.firstRow)
        XCTAssertEqual(row.sumTotalCost!, 1.42, accuracy: 0.0001)
        XCTAssertEqual(row.sumTotalTokens!, 12_400, accuracy: 0.0001)
        XCTAssertEqual(row.countCount!, 37, accuracy: 0.0001)
        XCTAssertEqual(row.avgLatency!, 412.5, accuracy: 0.0001)
        XCTAssertEqual(row.p95Latency!, 980, accuracy: 0.0001)
        XCTAssertEqual(response.data.count, 1)
    }

    func testDecodesModelRowsWithStringDimension() throws {
        let json = #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"0.42"},{"providedModelName":"claude-3-5-sonnet","sum_totalCost":0.11}]}"#
        let response = try MetricsResponseDecoder.decode(Data(json.utf8))
        XCTAssertEqual(response.data.count, 2)
        XCTAssertEqual(response.data[0].dimensionValue("providedModelName"), "gpt-4o")
        XCTAssertEqual(response.data[0].sumTotalCost!, 0.42, accuracy: 0.0001)
        XCTAssertEqual(response.data[1].dimensionValue("providedModelName"), "claude-3-5-sonnet")
        XCTAssertEqual(response.data[1].sumTotalCost!, 0.11, accuracy: 0.0001)
    }

    func testDecodesLevelRows() throws {
        let json = #"{"data":[{"level":"DEFAULT","count_count":"30"},{"level":"ERROR","count_count":3},{"level":"WARNING","count_count":"4"}]}"#
        let response = try MetricsResponseDecoder.decode(Data(json.utf8))
        XCTAssertEqual(response.data.count, 3)
        XCTAssertEqual(response.data[0].dimensionValue("level"), "DEFAULT")
        XCTAssertEqual(response.data[0].countCount!, 30, accuracy: 0.0001)
        XCTAssertEqual(response.data[1].dimensionValue("level"), "ERROR")
        XCTAssertEqual(response.data[1].countCount!, 3, accuracy: 0.0001)
    }
}
