import XCTest
@testable import LangfuseMenubar

final class ObservationsResponseDecodingTests: XCTestCase {
    func testDecodeLatestActivityFromSample() throws {
        let json = #"""
        {"data":[{"id":"obs-1","traceId":"tr-1","startTime":"2025-01-01T12:00:00.000Z","endTime":"2025-01-01T12:00:01.000Z","projectId":"p1","parentObservationId":null,"type":"GENERATION"}]}
        """#
        let date = try ObservationsResponseDecoder.latestActivity(from: Data(json.utf8))
        let expected = ObservationsResponseDecoder.parseISO8601("2025-01-01T12:00:00.000Z")
        XCTAssertEqual(date, expected)
    }

    func testDecodeWithoutFractionalSeconds() throws {
        let json = #"""
        {"data":[{"startTime":"2025-06-15T08:30:00Z"}]}
        """#
        let date = try ObservationsResponseDecoder.latestActivity(from: Data(json.utf8))
        let expected = ObservationsResponseDecoder.parseISO8601("2025-06-15T08:30:00Z")
        XCTAssertEqual(date, expected)
    }

    func testEmptyDataReturnsNil() throws {
        let json = #"""
        {"data":[]}
        """#
        let date = try ObservationsResponseDecoder.latestActivity(from: Data(json.utf8))
        XCTAssertNil(date)
    }

    func testMissingStartTimeReturnsNil() throws {
        let json = #"""
        {"data":[{"id":"obs-1","type":"SPAN"}]}
        """#
        let date = try ObservationsResponseDecoder.latestActivity(from: Data(json.utf8))
        XCTAssertNil(date)
    }

    func testIgnoresUnknownKeysIncludingIO() throws {
        // Extra input/output keys must not be stored; decoder only reads startTime.
        let json = #"""
        {"data":[{"id":"x","startTime":"2025-01-01T00:00:00.000Z","input":{"prompt":"secret"},"output":{"text":"secret"},"metadata":{"k":"v"},"model":"gpt"}]}
        """#
        let date = try ObservationsResponseDecoder.latestActivity(from: Data(json.utf8))
        XCTAssertNotNil(date)
        // Ensure we never model those fields on ObservationCore.
        let mirror = Mirror(reflecting: ObservationCore(startTime: date))
        let labels = Set(mirror.children.compactMap(\.label))
        XCTAssertEqual(labels, ["startTime"])
        XCTAssertFalse(labels.contains("input"))
        XCTAssertFalse(labels.contains("output"))
        XCTAssertFalse(labels.contains("metadata"))
        XCTAssertFalse(labels.contains("prompt"))
    }

    func testMalformedJSONThrows() {
        XCTAssertThrowsError(try ObservationsResponseDecoder.latestActivity(from: Data("{nope".utf8))) { error in
            let mapped = AppError.map(error)
            guard case .malformedResponse = mapped else {
                return XCTFail("Expected malformedResponse, got \(mapped)")
            }
        }
    }

    func testParseISO8601FractionalAndPlain() {
        XCTAssertNotNil(ObservationsResponseDecoder.parseISO8601("2025-01-01T12:00:00.123Z"))
        XCTAssertNotNil(ObservationsResponseDecoder.parseISO8601("2025-01-01T12:00:00Z"))
        XCTAssertNil(ObservationsResponseDecoder.parseISO8601(""))
        XCTAssertNil(ObservationsResponseDecoder.parseISO8601("not-a-date"))
    }
}
