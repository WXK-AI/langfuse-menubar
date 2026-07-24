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

    func testFormatCostSymbolVsCode() {
        let symbol = Formatters.formatCost(1.42, style: .symbol)
        XCTAssertTrue(symbol.contains("1.42") || symbol.contains("1,42"))
        // Default currency formatter uses a symbol (often "$") — not a leading "USD " code.
        XCTAssertFalse(symbol.hasPrefix("USD "))

        let code = Formatters.formatCost(1.42, style: .code)
        XCTAssertEqual(code, "USD 1.42")

        let codeNeg = Formatters.formatCost(-2.5, style: .code)
        XCTAssertEqual(codeNeg, "-USD 2.50")

        XCTAssertEqual(Formatters.formatCost(nil, style: .code), "—")
    }

    func testFormatMenuBarCostIsCompactAndLocaleIndependent() {
        XCTAssertEqual(Formatters.formatMenuBarCost(1.42, style: .symbol), "$1.42")
        XCTAssertEqual(Formatters.formatMenuBarCost(1.42, style: .code), "USD 1.42")
        XCTAssertEqual(Formatters.formatMenuBarCost(-2.5, style: .symbol), "-$2.50")
        XCTAssertEqual(Formatters.formatMenuBarCost(-2.5, style: .code), "-USD 2.50")
        XCTAssertEqual(Formatters.formatMenuBarCost(nil), "—")
        XCTAssertEqual(Formatters.formatMenuBarCost(.nan), "—")
        XCTAssertEqual(Formatters.formatMenuBarCost(.infinity), "—")
    }

    func testFormatPercent() {
        XCTAssertEqual(Formatters.formatPercent(nil), "—")
        XCTAssertEqual(Formatters.formatPercent(0), "0.0%")
        XCTAssertEqual(Formatters.formatPercent(0.05), "5.0%")
        XCTAssertEqual(Formatters.formatPercent(1), "100.0%")
    }

    func testCompactCount() {
        XCTAssertEqual(Formatters.formatCompactCount(nil), "—")
        XCTAssertEqual(Formatters.formatCompactCount(999), "999")
        XCTAssertEqual(Formatters.formatCompactCount(12_400), "12.4K")
        XCTAssertEqual(Formatters.formatCompactCount(2_100_000), "2.1M")
        XCTAssertEqual(Formatters.formatCompactCount(1_200_000_000), "1.2B")
    }

    func testLatencyMs() {
        XCTAssertEqual(Formatters.formatLatencyMs(nil), "—")
        XCTAssertEqual(Formatters.formatLatencyMs(420), "420 ms")
        XCTAssertEqual(Formatters.formatLatencyMs(0), "0 ms")
        XCTAssertEqual(Formatters.formatLatencyMs(999), "999 ms")
        XCTAssertEqual(Formatters.formatLatencyMs(1000), "1.0 s")
        XCTAssertEqual(Formatters.formatLatencyMs(1200), "1.2 s")
        XCTAssertEqual(Formatters.formatLatencyMs(15_500), "15.5 s")
    }

    func testIntegerCount() {
        XCTAssertEqual(Formatters.formatIntegerCount(nil), "—")
        XCTAssertEqual(Formatters.formatIntegerCount(0), "0")
        XCTAssertEqual(Formatters.formatIntegerCount(3), "3")
        XCTAssertEqual(Formatters.formatIntegerCount(3.7), "4")
    }

    func testRelativeNever() {
        XCTAssertEqual(Formatters.formatRelativeRefresh(.distantPast), "Never")
    }
}
