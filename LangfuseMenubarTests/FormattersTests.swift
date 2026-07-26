import XCTest
@testable import LangfuseMenubar

final class FormattersTests: XCTestCase {
    func testFormatCostTwoDecimals() {
        XCTAssertEqual(Formatters.formatCost(1.4), "$1.40")
    }

    func testFormatCostNilPlaceholder() {
        XCTAssertEqual(Formatters.formatCost(nil), "—")
        XCTAssertEqual(Formatters.formatCost(nil, placeholder: "n/a"), "n/a")
    }

    func testFormatCostZero() {
        XCTAssertEqual(Formatters.formatCost(0), "$0.00")
    }

    func testFormatCostSymbolVsCode() {
        XCTAssertEqual(Formatters.formatCost(1.42, style: .symbol), "$1.42")
        XCTAssertEqual(Formatters.formatCost(1.42, style: .code), "USD 1.42")
        XCTAssertEqual(Formatters.formatCost(-2.5, style: .symbol), "-$2.50")
        XCTAssertEqual(Formatters.formatCost(-2.5, style: .code), "-USD 2.50")
        XCTAssertEqual(Formatters.formatCost(nil, style: .code), "—")
    }

    func testFormatCostGroupsThousands() {
        XCTAssertEqual(Formatters.formatCost(999.5, style: .symbol), "$999.50")
        XCTAssertEqual(Formatters.formatCost(12_345.67, style: .symbol), "$12,345.67")
        XCTAssertEqual(Formatters.formatCost(12_345.67, style: .code), "USD 12,345.67")
        XCTAssertEqual(Formatters.formatCost(1_234_567.89, style: .symbol), "$1,234,567.89")
        XCTAssertEqual(Formatters.formatCost(-12_345.67, style: .symbol), "-$12,345.67")
    }

    func testFormatCostDropsSignWhenAmountRoundsToZero() {
        XCTAssertEqual(Formatters.formatCost(-0.004, style: .symbol), "$0.00")
        XCTAssertEqual(Formatters.formatCost(-0.004, style: .code), "USD 0.00")
        XCTAssertEqual(Formatters.formatCost(-0.006, style: .symbol), "-$0.01")
        // Half a cent rounds away from zero, so the sign stays.
        XCTAssertEqual(Formatters.formatCost(0.005, style: .symbol), "$0.01")
        XCTAssertEqual(Formatters.formatCost(-0.005, style: .symbol), "-$0.01")
    }

    func testFormatCostNonFinite() {
        XCTAssertEqual(Formatters.formatCost(.nan), "—")
        XCTAssertEqual(Formatters.formatCost(.infinity), "—")
        XCTAssertEqual(Formatters.formatCost(-.infinity, placeholder: "n/a"), "n/a")
    }

    /// The menu-bar label uses this text; non-ASCII locale marks break its measured width.
    func testFormatCostStaysPlainASCII() {
        for style in CurrencyDisplayStyle.allCases {
            let formatted = Formatters.formatCost(1_234_567.89, style: style)
            XCTAssertTrue(
                formatted.unicodeScalars.allSatisfy { $0.isASCII },
                "\(formatted) contains non-ASCII characters"
            )
        }
    }

    /// Asserts the pin rather than the output: every other assertion here runs under the host's
    /// locale, so on a US machine they all still pass with the pin removed.
    func testAmountFormatterStaysPinnedToAFixedLocale() {
        XCTAssertEqual(Formatters.amountFormatterLocale.identifier, "en_US_POSIX")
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
