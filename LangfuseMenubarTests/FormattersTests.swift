import XCTest
@testable import LangfuseMenubar

final class FormattersTests: XCTestCase {
    func testFormatCostTwoDecimals() {
        let formatted = Formatters.formatCost(1.4)
        XCTAssertTrue(formatted.contains("1.40") || formatted.contains("1,40"))
        XCTAssertNotEqual(formatted, "—")
    }

    func testFormatCostNilPlaceholder() {
        XCTAssertEqual(Formatters.formatCost(nil), "—")
        XCTAssertEqual(Formatters.formatCost(nil, placeholder: "n/a"), "n/a")
    }

    func testFormatCostZero() {
        let formatted = Formatters.formatCost(0)
        XCTAssertTrue(formatted.contains("0.00") || formatted.contains("0,00"))
    }

    func testCompactCount() {
        XCTAssertEqual(Formatters.formatCompactCount(nil), "—")
        XCTAssertEqual(Formatters.formatCompactCount(999), "999")
        XCTAssertEqual(Formatters.formatCompactCount(12_400), "12.4K")
        XCTAssertEqual(Formatters.formatCompactCount(2_100_000), "2.1M")
        XCTAssertEqual(Formatters.formatCompactCount(1_200_000_000), "1.2B")
    }

    func testRelativeNever() {
        XCTAssertEqual(Formatters.formatRelativeRefresh(.distantPast), "Never")
    }
}
