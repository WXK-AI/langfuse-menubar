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

    // MARK: - Expanded relational validation (review follow-up)

    /// Heatmap metric mismatching the query metric is rejected.
    func testHeatmapMetricMismatchFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.heatmap.metric = "requests"
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot(let detail) = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
            XCTAssertTrue(detail.contains("metric"))
        }
    }

    /// Heatmap unit inconsistent with the query metric is rejected.
    func testHeatmapUnitMismatchFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.heatmap.unit = .USD
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data))
    }

    /// Heatmap timezone must match the query timezone.
    func testHeatmapTimezoneMismatchFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.heatmap.timeZone = "UTC"
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data))
    }

    /// A day referencing a source outside the query filter is rejected
    /// (query-filter containment).
    func testDaySourceOutsideQueryFilterFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        // The fixture query filters to demo-codex; demo-claude exists but is
        // outside the filter.
        bad.heatmap.days[0].sourceIds = ["demo-claude"]
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot(let detail) = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
            XCTAssertTrue(detail.contains("outside the query filter"), detail)
        }
    }

    /// Breakdown rows must reference existing sources within the filter.
    func testBreakdownRowSourceReferenceFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        let tools = try XCTUnwrap(bad.breakdowns.first { $0.id == "tools" })
        var row = try XCTUnwrap(tools.rows.first)
        row.sourceIds = ["no-such"]
        bad.breakdowns[0].rows = [row]
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data))
    }

    /// Trend days must cover exactly the heatmap days.
    func testTrendHeatmapDayCountMismatchFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        bad.trend.days.removeLast()
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot(let detail) = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
            XCTAssertTrue(detail.contains("different day counts"), detail)
        }
    }

    /// A card referencing an unresolved-overlap source is rejected: unresolved
    /// measures never enter combined totals.
    func testUnresolvedSourceInCardFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        // Clear the query filter so the containment rule does not fire first;
        // this test targets the unresolved-overlap rule alone.
        bad.query.sourceIds = []
        bad.sources.append(InsightsSource(
            id: "overlap-unknown",
            displayName: "Overlapping Observer",
            harnessId: nil,
            providerId: nil,
            accountId: nil,
            state: .collecting,
            capabilities: [.tokenHistory],
            collectionStartDay: nil,
            lastSuccessAt: nil,
            overlapPolicy: .unresolved,
            coverageNote: nil
        ))
        bad.cards[0].sourceIds = ["overlap-unknown"]
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot(let detail) = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
            XCTAssertTrue(detail.contains("unresolved"), detail)
        }
    }

    /// A complete-coverage period card disagreeing with the heatmap sum is
    /// rejected (total consistency).
    func testPeriodCardHeatmapDisagreementFails() throws {
        let snapshot = try InsightsSnapshotCodec.decode(try fixtureData("demo.complete"))
        var bad = snapshot
        let periodIndex = try XCTUnwrap(bad.cards.firstIndex { $0.id == "periodTokens" })
        bad.cards[periodIndex].measure.value = bad.cards[periodIndex].measure.value.map { $0 + 1_000 }
        let data = try InsightsSnapshotCodec.makeEncoder().encode(bad)
        XCTAssertThrowsError(try InsightsSnapshotCodec.decode(data)) { error in
            guard case InsightsContractError.invalidSnapshot(let detail) = error else {
                return XCTFail("Expected invalidSnapshot, got \(error)")
            }
            XCTAssertTrue(detail.contains("disagrees with the heatmap sum"), detail)
        }
    }

    /// The unsupported-version error text interpolates real values, not a
    /// literal backslash sequence.
    func testUnsupportedVersionErrorTextIsInterpolated() {
        let error = InsightsContractError.unsupportedSchemaVersion(7)
        let text = error.errorDescription ?? ""
        XCTAssertTrue(text.contains("7"), "version interpolated: \(text)")
        XCTAssertFalse(text.contains("\\("), "no literal \\( in: \(text)")
        XCTAssertTrue(text.contains("1"), "supported version interpolated: \(text)")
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
