import XCTest
@testable import LangfuseMenubar

/// Health sample: errors and total observations are only ever replaced as a
/// pair from the same count-by-level response.
final class HealthSampleTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func levelsResponse(_ rows: [(level: String?, count: String?)]) throws -> MetricsResponse {
        let rowStrings: [String] = rows.map { row in
            var fields: [String] = []
            if let level = row.level {
                fields.append(#""level":"\#(level)""#)
            }
            if let count = row.count {
                fields.append(#""count_count":"\#(count)""#)
            }
            return "{" + fields.joined(separator: ",") + "}"
        }
        let json = #"{"data":[\#(rowStrings.joined(separator: ","))]}"#
        return try MetricsResponseDecoder.decode(Data(json.utf8))
    }

    func testErrorRateFromPairedSample() throws {
        let response = try levelsResponse([("ERROR", "10"), ("DEFAULT", "90")])
        let sample = DailyMetricsAssembler.healthSample(
            from: response,
            windowStart: t0,
            windowEnd: t0.addingTimeInterval(86_400),
            sampledAt: t0
        )
        XCTAssertEqual(sample?.errorCount, 10)
        XCTAssertEqual(sample?.totalObservations ?? -1, 100)
        XCTAssertEqual(sample?.errorRate ?? -1, 0.1, accuracy: 0.000_000_1)
    }

    func testMalformedRowInvalidatesWholeSample() throws {
        // A row missing its count must not silently sum as zero errors.
        let response = try levelsResponse([("ERROR", "5"), ("DEFAULT", nil)])
        let sample = DailyMetricsAssembler.healthSample(
            from: response,
            windowStart: t0,
            windowEnd: t0,
            sampledAt: t0
        )
        XCTAssertNil(sample, "incomplete level rows cannot manufacture zero errors")
    }

    func testBlankLevelRowInvalidatesSample() throws {
        let response = try levelsResponse([("ERROR", "5"), ("", "10")])
        let sample = DailyMetricsAssembler.healthSample(
            from: response,
            windowStart: t0,
            windowEnd: t0,
            sampledAt: t0
        )
        XCTAssertNil(sample)
    }

    func testMissingLevelRowInvalidatesSample() throws {
        let response = try levelsResponse([("ERROR", "5"), (nil, "10")])
        let sample = DailyMetricsAssembler.healthSample(
            from: response,
            windowStart: t0,
            windowEnd: t0,
            sampledAt: t0
        )
        XCTAssertNil(sample)
    }

    func testZeroTotalYieldsNilRate() throws {
        let response = try levelsResponse([])
        let sample = DailyMetricsAssembler.healthSample(
            from: response,
            windowStart: t0,
            windowEnd: t0,
            sampledAt: t0
        )
        XCTAssertEqual(sample?.totalObservations, 0)
        XCTAssertNil(sample?.errorRate)
    }

    /// The regression from the improvement plan: 10 errors / 100 observations
    /// must not become a displayed 1% when totals alone reach 1,000.
    func testTotalsOnlyUpdateCannotMoveErrorRate() {
        var snapshot = UsageSnapshot.empty
        let context = QueryContext(
            connectionID: UUID(),
            normalizedHost: "https://example.test",
            publicKey: "pk",
            timeZoneIdentifier: "UTC",
            dayStart: t0,
            dayEnd: t0.addingTimeInterval(86_400),
            credentialRevision: 0
        )

        var first = SectionedFetchResult(
            totals: DailyMetrics(observationCount: 100, totalsRefreshedAt: t0)
        )
        first.record(.success(.totals, attemptedAt: t0))
        first.health = HealthSample(
            errorCount: 10,
            totalObservations: 100,
            windowStart: t0,
            windowEnd: t0.addingTimeInterval(86_400),
            sampledAt: t0
        )
        first.record(.success(.levels, attemptedAt: t0))
        snapshot.applyFetchResult(first, hostString: context.normalizedHost, context: context, at: t0)
        XCTAssertEqual(snapshot.metrics.errorRate!, 0.1, accuracy: 0.000_000_1)

        // Totals-only update: observations jump to 1,000 but no new sample.
        var second = SectionedFetchResult(
            totals: DailyMetrics(observationCount: 1_000, totalsRefreshedAt: t0)
        )
        second.record(.success(.totals, attemptedAt: t0))
        snapshot.applyFetchResult(second, hostString: context.normalizedHost, context: context, at: t0)

        XCTAssertEqual(snapshot.metrics.observationCount, 1_000)
        XCTAssertEqual(
            snapshot.metrics.errorRate!, 0.1, accuracy: 0.000_000_1,
            "a totals-only refresh must not re-derive the rate against the new denominator"
        )
        // Stale health does not clear a confirmed breach either.
        let warnings = ThresholdEvaluator.evaluate(
            metrics: snapshot.metrics,
            dailyCostWarning: nil,
            p95LatencyWarningMs: nil,
            errorRateWarning: 0.05
        )
        XCTAssertTrue(warnings.errorRateBreached)
    }
}
