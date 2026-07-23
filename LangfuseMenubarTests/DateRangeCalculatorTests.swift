import XCTest
@testable import LangfuseMenubar

final class DateRangeCalculatorTests: XCTestCase {
    func testLocalDayBoundsAreStartOfDayAndNextDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!

        var components = DateComponents()
        components.year = 2025
        components.month = 12
        components.day = 1
        components.hour = 15
        components.minute = 30
        let now = calendar.date(from: components)!

        let bounds = DateRangeCalculator.localDayBounds(now: now, calendar: calendar)

        let startComps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: bounds.start)
        XCTAssertEqual(startComps.year, 2025)
        XCTAssertEqual(startComps.month, 12)
        XCTAssertEqual(startComps.day, 1)
        XCTAssertEqual(startComps.hour, 0)
        XCTAssertEqual(startComps.minute, 0)

        let endComps = calendar.dateComponents([.year, .month, .day, .hour], from: bounds.end)
        XCTAssertEqual(endComps.year, 2025)
        XCTAssertEqual(endComps.month, 12)
        XCTAssertEqual(endComps.day, 2)
        XCTAssertEqual(endComps.hour, 0)

        XCTAssertEqual(bounds.end.timeIntervalSince(bounds.start), 86_400, accuracy: 0.001)
    }

    func testISO8601UTCHasZSuffix() {
        let date = Date(timeIntervalSince1970: 0)
        let string = DateRangeCalculator.iso8601UTCString(from: date)
        XCTAssertTrue(string.hasSuffix("Z") || string.contains("+00:00"))
        XCTAssertTrue(string.contains("1970-01-01"))
    }

    func testISO8601NoFraction() {
        let date = Date(timeIntervalSince1970: 1_735_689_600)
        let string = DateRangeCalculator.iso8601UTCStringNoFraction(from: date)
        XCTAssertFalse(string.contains("."))
        XCTAssertTrue(string.hasSuffix("Z") || string.contains("+00:00"))
    }
}
