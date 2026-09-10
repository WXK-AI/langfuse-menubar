import XCTest
@testable import LangfuseMenubar

/// Contract tests for the Insights v1 presentation schema:
/// - all three supplied fixtures decode and validate
/// - unsupported schema versions fail visibly
/// - invalid source references, null/coverage mismatches, nonfinite/negative
///   usage, and non-contiguous day arrays are rejected
/// - cards/heatmap/trend/breakdown consistency holds on the complete fixture
final class InsightsContractTests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        // Fixtures ship as bundle resources (see project.yml) so tests do not
        // depend on the runner's working directory.
        let bundle = Bundle(for: InsightsContractTests.self)
        let candidates = [
            bundle.url(forResource: name, withExtension: "json"),
            bundle.url(forResource: name, withExtension: "json", subdirectory: "fixtures"),
            bundle.url(forResource: name, withExtension: "json", subdirectory: "docs/insights/fixtures"),
        ].compactMap { $0 }
        for url in candidates {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        throw XCTSkip("Fixture \(name).json not found in test bundle")
    }

    // MARK: - All fixtures decode

    func testCompleteFixtureDecodes() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        XCTAssertEqual(snapshot.schemaVersion, 1)
        XCTAssertEqual(snapshot.mode, .demo)
        XCTAssertEqual(snapshot.query.metric, .tokens)
        XCTAssertEqual(snapshot.query.timeZone, "Asia/Kuala_Lumpur")
        XCTAssertFalse(snapshot.sources.isEmpty)
        XCTAssertFalse(snapshot.cards.isEmpty)
        // 182-day fixture: heatmap must cover the query range contiguously.
        let dayCount = snapshot.heatmap.days.count
        XCTAssertGreaterThan(dayCount, 180)
        XCTAssertEqual(snapshot.heatmap.days.first?.day, snapshot.query.startDay)
        XCTAssertEqual(snapshot.heatmap.days.last?.day, snapshot.query.endDay)
        XCTAssertFalse(snapshot.quotaAccounts.isEmpty)
    }

    func testPartialFixtureDecodes() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.partial"))
        XCTAssertEqual(snapshot.mode, .demo)
        // The partial fixture deliberately contains unavailable days and
        // unavailable quota windows: null values with unavailable coverage.
        let unavailableDays = snapshot.heatmap.days.filter { $0.coverage == .unavailable }
        XCTAssertFalse(unavailableDays.isEmpty, "partial fixture must exercise unavailable days")
        XCTAssertTrue(unavailableDays.allSatisfy { $0.value == nil })
        let unavailableQuota = snapshot.quotaAccounts.filter { $0.state == .unavailable }
        XCTAssertFalse(unavailableQuota.isEmpty, "partial fixture must exercise unavailable quota windows")
    }

    func testDisconnectedFixtureDecodes() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.disconnected"))
        XCTAssertEqual(snapshot.mode, .demo)
        // No fabricated history or limit values: every day unavailable, no
        // fabricated quota percentages.
        XCTAssertTrue(snapshot.heatmap.days.allSatisfy { $0.value == nil })
        XCTAssertTrue(snapshot.quotaAccounts.allSatisfy { $0.state == .disconnected })
        for quota in snapshot.quotaAccounts {
            for window in quota.windows {
                XCTAssertNil(window.usedPercent, "disconnected fixture fabricates no limit values")
            }
        }
    }

    // MARK: - Round-trip

    func testCompleteFixtureRoundTripsThroughEncoder() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        let data = try InsightsSnapshotCodec.makeEncoder().encode(snapshot)
        let redecoded = try InsightsSnapshotCodec.decode(data)
        XCTAssertEqual(redecoded.query, snapshot.query)
        XCTAssertEqual(redecoded.sources, snapshot.sources)
        XCTAssertEqual(redecoded.quotaAccounts, snapshot.quotaAccounts)
        XCTAssertEqual(redecoded.heatmap.days.count, snapshot.heatmap.days.count)
    }

    // MARK: - Visible failures

    func testUnsupportedSchemaVersionFailsVisibly() throws {
        let data = try fixtureData("demo.complete")
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload["schemaVersion"] = 2
        let future = try JSONSerialization.data(withJSONObject: payload)

        do {
            _ = try InsightsSnapshotCodec.decode(future)
            XCTFail("Unsupported schema version must fail visibly")
        } catch let error as InsightsContractError {
            XCTAssertEqual(error, .unsupportedSchemaVersion(2))
        }
    }

    func testInvalidSourceReferenceFails() throws {
        let data = try fixtureData("demo.complete")
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var cards = try XCTUnwrap(payload["cards"] as? [[String: Any]])
        cards[0]["sourceIds"] = ["no-such-source"]
        payload["cards"] = cards
        let mutated = try JSONSerialization.data(withJSONObject: payload)

        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(mutated)) { error in
            guard case InsightsContractError.invalidSnapshot = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
        }
    }

    func testNullValueWithNonUnavailableCoverageFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.cards[0].measure.value = nil
        bad.cards[0].measure.coverage = .complete
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidMeasure = error else {
                return XCTFail("Expected invalidMeasure, got \(error)")
            }
        }
    }

    func testNegativeUsageFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.cards[0].measure.value = -5
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidMeasure = error else {
                return XCTFail("Expected invalidMeasure, got \(error)")
            }
        }
    }

    func testNonContiguousHeatmapDaysFail() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.heatmap.days.remove(at: 10)
        bad.heatmap.days.remove(at: 10)
        // Keep the range endpoints intact but break contiguity in the middle.
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot = error else {
                return XCTFail("Expected invalidSnapshot for non-contiguous days, got \(error)")
            }
        }
    }

    // MARK: - Consistency between computed views

    func testCompleteFixtureCardsHeatmapTrendAgree() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))

        // Period-tokens card must equal the sum of heatmap day values when
        // every day is complete coverage (the complete fixture guarantees this
        // for its primary source).
        let periodCard = try XCTUnwrap(
            snapshot.cards.first { $0.id == "periodTokens" }
        )
        let periodValue = try XCTUnwrap(periodCard.measure.value)
        let daySum = snapshot.heatmap.days
            .filter { $0.value != nil }
            .reduce(0.0) { $0 + $1.value! }
        XCTAssertEqual(periodValue, daySum, accuracy: 1.0,
                       "period card must agree with the heatmap sum")

        // Trend must cover the same days as the heatmap with matching values.
        XCTAssertEqual(snapshot.trend.days.count, snapshot.heatmap.days.count)
        for (trendDay, heatDay) in zip(snapshot.trend.days, snapshot.heatmap.days) {
            XCTAssertEqual(trendDay.day, heatDay.day)
            if let tv = trendDay.value, let hv = heatDay.value {
                XCTAssertEqual(tv, hv, accuracy: 0.5, "trend/heatmap mismatch on \(heatDay.day)")
            } else {
                XCTAssertNil(trendDay.value)
                XCTAssertNil(heatDay.value)
            }
        }

        // Model breakdown rows must not exceed the period total (they are a
        // partition of the same usage, not additional usage).
        if let modelBreakdown = snapshot.breakdowns.first(where: { $0.id.contains("model") || $0.metric == "tokens" }) {
            let rowSum = modelBreakdown.rows.compactMap(\.value).reduce(0, +)
            XCTAssertLessThanOrEqual(rowSum, periodValue * 1.001,
                                     "breakdown rows must be a partition, not additional usage")
        }
    }

    // MARK: - Query validation

    func testInvalidQueryDateOrderFails() {
        var query = validQuery()
        query.startDay = "2026-09-10"
        query.endDay = "2026-09-01"
        XCTAssertThrowsError(try InsightsQuery.validate(query))
    }

    func testImpossibleCalendarDayFails() {
        XCTAssertFalse(InsightsQuery.isCalendarDate("2026-02-31"))
        XCTAssertFalse(InsightsQuery.isCalendarDate("2026-13-01"))
        XCTAssertFalse(InsightsQuery.isCalendarDate("not-a-date"))
        XCTAssertTrue(InsightsQuery.isCalendarDate("2026-02-28"))
        XCTAssertTrue(InsightsQuery.isCalendarDate("2024-02-29"))
    }

    func testUnknownTimezoneFails() {
        var query = validQuery()
        query.timeZone = "Mars/Olympus_Mons"
        XCTAssertThrowsError(try InsightsQuery.validate(query))
    }

    func testDuplicateSourceIdsFail() {
        var query = validQuery()
        query.sourceIds = ["a", "a"]
        XCTAssertThrowsError(try InsightsQuery.validate(query))
    }

    private func validQuery() -> InsightsQuery {
        InsightsQuery(
            startDay: "2026-09-01",
            endDay: "2026-09-10",
            timeZone: "Asia/Kuala_Lumpur",
            sourceIds: ["s1"],
            metric: .tokens
        )
    }
}
