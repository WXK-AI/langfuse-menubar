import XCTest
@testable import LangfuseMenubar

/// Contract-level checks on the demo seam: fixtures decode as contract v1,
/// every fixture is explicitly labeled demo, slicing answers filters without
/// fabricating values, and unsupported schema versions are rejected.
@MainActor
final class InsightsDemoProviderTests: XCTestCase {

    private func fixture(_ dataset: InsightsDemoDataset) throws -> InsightsPreviewSnapshot {
        try DemoInsightsProvider.loadFixture(dataset)
    }

    // MARK: - Fixture decoding

    func testAllFixturesDecodeAndAreDemoLabeled() throws {
        for dataset in InsightsDemoDataset.allCases {
            let snapshot = try fixture(dataset)
            XCTAssertEqual(snapshot.schemaVersion, 1)
            XCTAssertEqual(snapshot.mode, .demo, "\(dataset) must stay visibly labeled demo")
            XCTAssertEqual(snapshot.generatedAt, InsightsFormatting.parseISO8601("2026-09-09T15:00:00Z"))
        }
    }

    func testCompleteFixtureShape() throws {
        let snapshot = try fixture(.complete)
        XCTAssertEqual(snapshot.heatmap.days.count, 182)
        XCTAssertEqual(snapshot.quotaAccounts.count, 2)
        XCTAssertEqual(snapshot.cards.count, 4)
        XCTAssertTrue(snapshot.heatmap.days.allSatisfy { $0.coverage == .complete })
        // Breakdown rows are attribution of the same usage, never additive.
        let tools = snapshot.breakdowns.first { $0.id == "tools" }
        let period = snapshot.cards.first { $0.id == "periodTokens" }
        XCTAssertEqual(tools?.rows.compactMap(\.value).reduce(0, +), period?.measure.value)
    }

    func testPartialFixtureKeepsUnknownDaysNull() throws {
        let snapshot = try fixture(.partial)
        let unknown = snapshot.heatmap.days.filter { $0.coverage == .unavailable }
        XCTAssertEqual(unknown.count, 30)
        XCTAssertTrue(unknown.allSatisfy { $0.value == nil }, "Unknown days carry null, not zero")
    }

    func testDisconnectedFixtureHasNoFabricatedValues() throws {
        let snapshot = try fixture(.disconnected)
        XCTAssertTrue(snapshot.heatmap.days.allSatisfy { $0.value == nil && $0.coverage == .unavailable })
        XCTAssertTrue(snapshot.quotaAccounts.allSatisfy { $0.windows.isEmpty })
        XCTAssertTrue(snapshot.cards.allSatisfy { $0.measure.value == nil && $0.measure.basis == .unavailable })
    }

    func testUnsupportedSchemaVersionRejected() throws {
        let json = #"{"schemaVersion": 2}"#.data(using: .utf8)!
        XCTAssertThrowsError(try InsightsPreviewSnapshot.decode(json)) { error in
            guard case InsightsPreviewError.unsupportedSchemaVersion(2) = error else {
                return XCTFail("Expected unsupportedSchemaVersion(2), got \(error)")
            }
        }
    }

    // MARK: - Slicing

    func testSliceNarrowsPeriodWithoutInventingDays() async throws {
        let provider = DemoInsightsProvider(dataset: .complete)
        let query = InsightsPreviewQuery(
            startDay: "2026-09-01", endDay: "2026-09-09",
            timeZone: "Asia/Kuala_Lumpur", sourceIds: ["demo-codex"], metric: "tokens"
        )
        await provider.load(query: query)
        let snapshot = try XCTUnwrap(provider.snapshot)
        XCTAssertEqual(snapshot.heatmap.days.count, 9)
        XCTAssertEqual(snapshot.heatmap.days.first?.day, "2026-09-01")
        XCTAssertEqual(snapshot.heatmap.days.last?.day, "2026-09-09")
        XCTAssertEqual(snapshot.query.startDay, "2026-09-01")
    }

    func testSliceWithDeselectedSourceMakesDaysUnknown() async throws {
        let provider = DemoInsightsProvider(dataset: .complete)
        // Only the quota-only Claude source selected: no token history.
        let query = InsightsPreviewQuery(
            startDay: "2026-09-01", endDay: "2026-09-09",
            timeZone: "Asia/Kuala_Lumpur", sourceIds: ["demo-claude"], metric: "tokens"
        )
        await provider.load(query: query)
        let snapshot = try XCTUnwrap(provider.snapshot)
        XCTAssertTrue(snapshot.heatmap.days.allSatisfy { $0.value == nil && $0.coverage == .unavailable },
                      "A source without token history yields unknown days, never zeros")
        let period = snapshot.cards.first { $0.id == "periodTokens" }
        XCTAssertNil(period?.measure.value)
        XCTAssertEqual(period?.measure.coverage, .unavailable)
    }

    func testSliceUnsupportedMetricProducesUnknownNotZero() async throws {
        let provider = DemoInsightsProvider(dataset: .complete)
        let query = InsightsPreviewQuery(
            startDay: "2026-09-01", endDay: "2026-09-09",
            timeZone: "Asia/Kuala_Lumpur", sourceIds: ["demo-codex"], metric: "requests"
        )
        await provider.load(query: query)
        let snapshot = try XCTUnwrap(provider.snapshot)
        XCTAssertTrue(snapshot.heatmap.days.allSatisfy { $0.value == nil })
    }

    func testSlicePartialCoverageRecomputesPeriodCard() async throws {
        let provider = DemoInsightsProvider(dataset: .partial)
        let query = InsightsPreviewQuery(
            startDay: "2026-03-12", endDay: "2026-09-09",
            timeZone: "Asia/Kuala_Lumpur", sourceIds: ["demo-codex"], metric: "tokens"
        )
        await provider.load(query: query)
        let snapshot = try XCTUnwrap(provider.snapshot)
        let period = snapshot.cards.first { $0.id == "periodTokens" }
        XCTAssertEqual(period?.measure.coverage, .partial)
        // Re-summed over known days only; must not exceed the fixture's own partial total.
        let known = snapshot.heatmap.days.compactMap(\.value).reduce(0, +)
        XCTAssertEqual(period?.measure.value, known)
    }

    func testDemoClockPinsToGeneratedAt() async throws {
        let viewModel = InsightsViewModel(provider: DemoInsightsProvider(dataset: .complete))
        await viewModel.loadInitial()
        XCTAssertEqual(viewModel.now, InsightsFormatting.parseISO8601("2026-09-09T15:00:00Z"),
                       "Demo previews use the fixture clock so quota states stay stable")
        XCTAssertTrue(viewModel.isDemo)
    }
}
