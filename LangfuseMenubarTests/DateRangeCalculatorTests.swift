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

    func testNextLocalMidnightIsStartOfNextDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!

        var components = DateComponents()
        components.year = 2025
        components.month = 12
        components.day = 1
        components.hour = 15
        components.minute = 30
        let now = calendar.date(from: components)!

        let next = DateRangeCalculator.nextLocalMidnight(after: now, calendar: calendar)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: next)
        XCTAssertEqual(comps.year, 2025)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 2)
        XCTAssertEqual(comps.hour, 0)
        XCTAssertEqual(comps.minute, 0)
        XCTAssertEqual(comps.second, 0)
        XCTAssertGreaterThan(next, now)
    }

    func testNextLocalMidnightFromExactlyMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 10
        components.hour = 0
        components.minute = 0
        components.second = 0
        let midnight = calendar.date(from: components)!

        let next = DateRangeCalculator.nextLocalMidnight(after: midnight, calendar: calendar)
        // Strictly after: next calendar day, not “now”.
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: next)
        XCTAssertEqual(comps.day, 11)
        XCTAssertEqual(comps.hour, 0)
        XCTAssertGreaterThan(next, midnight)
        XCTAssertEqual(next.timeIntervalSince(midnight), 86_400, accuracy: 0.001)
    }

    func testNextLocalMidnightMatchesLocalDayBoundsEnd() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!

        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 15
        components.hour = 9
        let now = calendar.date(from: components)!

        let bounds = DateRangeCalculator.localDayBounds(now: now, calendar: calendar)
        let next = DateRangeCalculator.nextLocalMidnight(after: now, calendar: calendar)
        XCTAssertEqual(next, bounds.end)
    }
}
