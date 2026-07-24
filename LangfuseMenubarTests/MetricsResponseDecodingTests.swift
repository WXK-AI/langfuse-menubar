import XCTest
@testable import LangfuseMenubar

final class MetricsResponseDecodingTests: XCTestCase {
    func testTimeDimensionAccessorSupportsISODateAndNumericCost() throws {
        let response = try MetricsResponseDecoder.decode(Data(#"{"data":[{"time_dimension":"2025-01-02","sum_totalCost":1.25}]}"#.utf8))

        XCTAssertEqual(response.data.first?.timeDimensionValue, "2025-01-02")
        XCTAssertEqual(response.data.first?.sumTotalCost, 1.25)
    }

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

    func testInvalidNumericStringMetricThrows() {
        let json = #"{"data":[{"sum_totalCost":"invalid"}]}"#
        XCTAssertThrowsError(try MetricsResponseDecoder.decode(Data(json.utf8))) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testEmptyAndNullStringMetricsTolerateAsNil() throws {
        let empty = #"{"data":[{"sum_totalCost":""}]}"#
        let costEmpty = try MetricsResponseDecoder.extractTodayCost(from: Data(empty.utf8))
        XCTAssertNil(costEmpty)

        let nullStr = #"{"data":[{"sum_totalCost":"null"}]}"#
        let costNull = try MetricsResponseDecoder.extractTodayCost(from: Data(nullStr.utf8))
        XCTAssertNil(costNull)

        let ws = #"{"data":[{"sum_totalCost":"   "}]}"#
        let costWS = try MetricsResponseDecoder.extractTodayCost(from: Data(ws.utf8))
        XCTAssertNil(costWS)
    }

    func testNonFiniteDoubleThrows() {
        // JSON does not allow bare NaN; use a string that parses to inf via Double.
        // Encode via a number that is non-finite is not valid JSON — test FlexibleNumber path
        // and string "inf" / "nan" if Double accepts them.
        if Double("nan")?.isNaN == true {
            let json = #"{"data":[{"sum_totalCost":"nan"}]}"#
            XCTAssertThrowsError(try MetricsResponseDecoder.decode(Data(json.utf8))) { error in
                guard let appError = error as? AppError,
                      case .malformedResponse = appError else {
                    return XCTFail("Expected malformedResponse for nan, got \(error)")
                }
            }
        }
        if Double("inf")?.isInfinite == true {
            let json = #"{"data":[{"sum_totalCost":"inf"}]}"#
            XCTAssertThrowsError(try MetricsResponseDecoder.decode(Data(json.utf8))) { error in
                guard let appError = error as? AppError,
                      case .malformedResponse = appError else {
                    return XCTFail("Expected malformedResponse for inf, got \(error)")
                }
            }
        }

        // Direct FlexibleValue with non-finite double init is not via JSON; decode path above covers strings.
        // Construct JSON number via NSNumber isn't straightforward for nan — FlexibleNumber unit:
        let nanValue = FlexibleValue(doubleValue: Double.nan)
        // Stored doubles from init(doubleValue:) are not re-validated; decode path is the gate.
        _ = nanValue
    }

    func testFlexibleNumberRejectsGarbageString() {
        let data = Data(#""not-a-number""#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FlexibleNumber.self, from: data))
    }

    func testDimensionNonNumericStringStillDecodes() throws {
        // Model names must remain valid even though they are non-numeric strings.
        let json = #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"0.5"}]}"#
        let response = try MetricsResponseDecoder.decode(Data(json.utf8))
        XCTAssertEqual(response.data[0].dimensionValue("providedModelName"), "gpt-4o")
        XCTAssertEqual(response.data[0].sumTotalCost!, 0.5, accuracy: 0.0001)
    }
}
