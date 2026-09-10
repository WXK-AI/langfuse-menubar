import XCTest
@testable import LangfuseMenubar

/// Aggregation correctness: timezone-safe day construction (UTC,
/// Asia/Kuala_Lumpur, a negative UTC offset, a DST transition), unknown-period
/// semantics (null/unavailable, never zero), overlap policy enforcement
/// (primary/supplemental/unresolved without double counting), current-day
/// partiality with an injected clock, and query-filter containment.
final class UsageAggregatorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_789_000_000) // fixed injected clock

    private func measure(value: Double?, coverage: CoverageState = .complete) -> UsageMeasure {
        UsageMeasure(
            value: value,
            unit: .tokens,
            basis: .reported,
            coverage: coverage,
            sourceId: "s",
            harnessId: nil,
            providerId: nil,
            accountId: nil,
            scopeStart: now,
            scopeEnd: now.addingTimeInterval(86_400),
            bucketTimeZoneIdentifier: "UTC",
            observedAt: now
        )
    }

    private func bucket(
        sourceId: String = "primary-src",
        accountId: String? = nil,
        day: String,
        tokens: Double?
    ) -> ProviderDayBucket {
        var metrics: [UsageMetricKey: UsageMeasure] = [:]
        if let tokens {
            metrics[.totalTokens] = measure(value: tokens)
        }
        return ProviderDayBucket(
            sourceId: sourceId,
            accountId: accountId,
            day: day,
            bucketStart: now,
            bucketEnd: now.addingTimeInterval(86_400),
            bucketTimeZone: "UTC",
            metrics: metrics,
            revision: 1
        )
    }

    private func registration(
        _ id: String,
        policy: OverlapPolicy = .primary
    ) -> SourceRegistration {
        SourceRegistration(
            sourceId: id,
            displayName: id,
            harness: nil,
            provider: nil,
            account: nil,
            connectionState: .connected,
            capabilities: [.tokenHistory],
            overlapPolicy: policy,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: nil
        )
    }

    private func query(
        start: String = "2026-09-01",
        end: String = "2026-09-05",
        timeZone: String = "UTC",
        sourceIds: [String] = []
    ) -> InsightsQuery {
        InsightsQuery(startDay: start, endDay: end, timeZone: timeZone, sourceIds: sourceIds, metric: .tokens)
    }

    // MARK: - Timezone-safe day construction

    func testUTCDayConstruction() {
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-09-01", tokens: 10), bucket(day: "2026-09-03", tokens: 30)],
            query: query(),
            sources: [registration("primary-src")],
            now: now
        )
        XCTAssertEqual(result.heatmap.map(\.day), ["2026-09-01", "2026-09-02", "2026-09-03", "2026-09-04", "2026-09-05"])
        XCTAssertEqual(result.heatmap[0].value, 10)
        XCTAssertNil(result.heatmap[1].value)
        XCTAssertEqual(result.heatmap[1].coverage, .unavailable, "no source observed → unavailable, not zero")
        XCTAssertEqual(result.heatmap[2].value, 30)
    }

    func testAsiaKualaLumpurDayConstruction() {
        // UTC+8, no DST: the same range covers five consecutive local days.
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-09-01", tokens: 5)],
            query: query(timeZone: "Asia/Kuala_Lumpur"),
            sources: [registration("primary-src")],
            now: now
        )
        XCTAssertEqual(result.heatmap.count, 5)
        XCTAssertEqual(result.heatmap.first?.day, "2026-09-01")
        XCTAssertEqual(result.heatmap.last?.day, "2026-09-05")
        XCTAssertEqual(result.heatmap[0].value, 5)
    }

    func testNegativeOffsetDayConstruction() {
        // America/New_York: UTC-4/-5. A bucket labeled by NY days matches.
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-09-01", tokens: 7)],
            query: query(timeZone: "America/New_York"),
            sources: [registration("primary-src")],
            now: now
        )
        XCTAssertEqual(result.heatmap.count, 5)
        XCTAssertEqual(result.heatmap[0].day, "2026-09-01")
        XCTAssertEqual(result.heatmap[0].value, 7)
    }

    /// Day construction across the US DST fall-back (2026-11-01, EDT → EST):
    /// days remain contiguous 25-hour-wall-clock calendar days.
    func testDSTTransitionDayContiguity() {
        let dstQuery = InsightsQuery(
            startDay: "2026-10-30", endDay: "2026-11-03",
            timeZone: "America/New_York", sourceIds: [], metric: .tokens
        )
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-11-01", tokens: 9)],
            query: dstQuery,
            sources: [registration("primary-src")],
            now: now
        )
        XCTAssertEqual(
            result.heatmap.map(\.day),
            ["2026-10-30", "2026-10-31", "2026-11-01", "2026-11-02", "2026-11-03"],
            "contiguous days across the DST transition"
        )
        XCTAssertEqual(result.heatmap[2].value, 9)
    }

    /// A bucket whose day label was produced in an unknown source timezone
    /// stays source-defined: the label is used as-is, never relabeled.
    func testUnknownBucketTimezoneStaysSourceDefined() {
        var b = bucket(day: "2026-09-02", tokens: 12)
        b.bucketTimeZone = nil
        let result = UsageAggregator.buildDays(
            buckets: [b],
            query: query(),
            sources: [registration("primary-src")],
            now: makeDay("2026-09-02", "12:00:00")
        )
        XCTAssertEqual(result.heatmap[1].value, 12, "source-defined day label used as-is")
        XCTAssertEqual(result.heatmap[1].coverage, .partial, "current-day apart, coverage from the measure")
    }

    // MARK: - Unknown period semantics

    /// An entirely unknown period yields null/unavailable everywhere — cards
    /// included. Missing data is never rendered as zero.
    func testEntirelyUnknownPeriodIsUnavailable() {
        let result = UsageAggregator.buildDays(
            buckets: [],
            query: query(),
            sources: [registration("primary-src")],
            now: now
        )
        XCTAssertTrue(result.heatmap.allSatisfy { $0.value == nil && $0.coverage == .unavailable })
        XCTAssertTrue(result.heatmap.allSatisfy { $0.sourceIds.isEmpty })

        let cards = UsageAggregator.buildCards(days: result, query: query(), sources: [registration("primary-src")], now: now)
        for card in cards {
            XCTAssertNil(card.measure.value, "card \(card.id) must be null for an unknown period")
            XCTAssertEqual(card.measure.coverage, .unavailable)
            XCTAssertTrue(card.sourceIds.isEmpty, "card \(card.id) claims no sources for an unknown period")
        }
    }

    /// A measured zero with complete coverage is a real zero, distinct from
    /// unknown.
    func testMeasuredZeroIsNotUnknown() {
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-09-01", tokens: 0)],
            query: query(),
            sources: [registration("primary-src")],
            now: makeDay("2026-09-02", "12:00:00")
        )
        XCTAssertEqual(result.heatmap[0].value, 0, "measured zero kept as zero")
        XCTAssertEqual(result.heatmap[0].coverage, .complete, "a fully observed past day, zero usage")
        XCTAssertFalse(result.heatmap[0].sourceIds.isEmpty)
    }

    /// A bucket present but with the metric unavailable leaves the day
    /// null+unavailable (the contract's null/coverage pairing), never zero —
    /// and a day where another source did report values becomes partial.
    func testBucketWithoutMetricLeavesDayUnknownForMetric() {
        let b = bucket(day: "2026-09-01", tokens: nil)
        let result = UsageAggregator.buildDays(
            buckets: [b],
            query: query(),
            sources: [registration("primary-src")],
            now: makeDay("2026-09-02", "12:00:00")
        )
        XCTAssertNil(result.heatmap[0].value, "unavailable metric is not zero")
        XCTAssertEqual(result.heatmap[0].coverage, .unavailable, "no valued source → unknown for the metric")
        XCTAssertTrue(result.heatmap[0].sourceIds.isEmpty)

        // Mixed: one source valued the day, another was present without the
        // metric — the day's value stands but its coverage is partial.
        let mixed = UsageAggregator.buildDays(
            buckets: [
                bucket(sourceId: "a", day: "2026-09-01", tokens: 30),
                bucket(sourceId: "b", day: "2026-09-01", tokens: nil)
            ],
            query: query(),
            sources: [registration("a"), registration("b")],
            now: makeDay("2026-09-02", "12:00:00")
        )
        XCTAssertEqual(mixed.heatmap[0].value, 30)
        XCTAssertEqual(mixed.heatmap[0].coverage, .partial, "a present-but-metricless source makes the day partial")
        XCTAssertEqual(mixed.heatmap[0].sourceIds, ["a"])
    }

    // MARK: - Overlap policies

    /// Supplemental sources never add to totals; unresolved sources are
    /// excluded and reported.
    func testOverlapPoliciesWithoutDoubleCounting() {
        let buckets = [
            bucket(sourceId: "primary-src", day: "2026-09-01", tokens: 100),
            bucket(sourceId: "langfuse", day: "2026-09-01", tokens: 100),     // same requests observed again
            bucket(sourceId: "unknown-policy", day: "2026-09-01", tokens: 50) // overlap unestablished
        ]
        let sources = [
            registration("primary-src", policy: .primary),
            registration("langfuse", policy: .supplemental),
            registration("unknown-policy", policy: .unresolved)
        ]
        let result = UsageAggregator.buildDays(
            buckets: buckets,
            query: query(),
            sources: sources,
            now: now
        )
        XCTAssertEqual(result.heatmap[0].value, 100, "only the primary source contributes; the overlapping observation must not double count")
        XCTAssertEqual(result.heatmap[0].sourceIds, ["primary-src"])
        XCTAssertEqual(result.supplementalSourceIds, ["langfuse"])
        XCTAssertEqual(result.unresolvedSourceIds, ["unknown-policy"])
    }

    /// Cards list only primary sources contributing to the query filter.
    func testCardsListOnlyPrimarySources() {
        let buckets = [
            bucket(sourceId: "primary-src", day: "2026-09-01", tokens: 100),
            bucket(sourceId: "primary-src", day: "2026-09-02", tokens: 40),
            bucket(sourceId: "langfuse", day: "2026-09-01", tokens: 100)
        ]
        let sources = [
            registration("primary-src", policy: .primary),
            registration("langfuse", policy: .supplemental)
        ]
        let result = UsageAggregator.buildDays(buckets: buckets, query: query(), sources: sources, now: now)
        let cards = UsageAggregator.buildCards(days: result, query: query(), sources: sources, now: now)
        let period = cards.first { $0.id == "period_tokens" }
        XCTAssertEqual(period?.measure.value, 140)
        XCTAssertEqual(period?.sourceIds, ["primary-src"], "supplemental source never appears in combined totals")
        let activeDays = cards.first { $0.id == "activeDays" }
        XCTAssertEqual(activeDays?.measure.value, 2)
    }

    // MARK: - Injected now / current-day partiality

    /// The current day of the injected clock is partial even when the bucket
    /// claims complete coverage; a past day stays complete.
    func testCurrentDayPartialWithInjectedNow() {
        // 2026-09-02 12:00 UTC.
        let midDay = makeDay("2026-09-02", "12:00:00")
        let result = UsageAggregator.buildDays(
            buckets: [
                bucket(day: "2026-09-01", tokens: 10),
                bucket(day: "2026-09-02", tokens: 20)
            ],
            query: query(),
            sources: [registration("primary-src")],
            now: midDay
        )
        XCTAssertEqual(result.heatmap[0].coverage, .complete, "a fully observed past day is complete")
        XCTAssertEqual(result.heatmap[1].coverage, .partial, "the current day is partial by nature")
        let cards = UsageAggregator.buildCards(days: result, query: query(), sources: [registration("primary-src")], now: now)
        let period = cards.first { $0.id == "period_tokens" }
        XCTAssertEqual(period?.measure.coverage, .partial)
    }

    /// With currentDayPartial disabled, a fully observed current day is
    /// complete (used when the provider day has genuinely ended).
    func testCurrentDayPartialCanBeDisabled() {
        let midDay = makeDay("2026-09-02", "12:00:00")
        let result = UsageAggregator.buildDays(
            buckets: [bucket(day: "2026-09-02", tokens: 20)],
            query: query(),
            sources: [registration("primary-src")],
            now: midDay,
            currentDayPartial: false
        )
        XCTAssertEqual(result.heatmap[1].coverage, .complete)
    }

    /// The "today" card uses the injected clock's day in the reporting zone.
    func testTodayCardUsesInjectedNowInReportingZone() {
        // 2026-09-01 23:30 UTC is already 2026-09-02 in Kuala Lumpur (+8).
        let lateUTC = makeDay("2026-09-01", "23:30:00")
        let result = UsageAggregator.buildDays(
            buckets: [
                bucket(day: "2026-09-01", tokens: 10),
                bucket(day: "2026-09-02", tokens: 20)
            ],
            query: query(timeZone: "Asia/Kuala_Lumpur"),
            sources: [registration("primary-src")],
            now: lateUTC
        )
        let cards = UsageAggregator.buildCards(
            days: result,
            query: query(timeZone: "Asia/Kuala_Lumpur"),
            sources: [registration("primary-src")],
            now: lateUTC
        )
        let today = cards.first { $0.id == "today_tokens" }
        XCTAssertEqual(today?.measure.value, 20, "today follows the reporting zone's calendar day")
    }

    // MARK: - Query filter

    func testQueryFilterRestrictsBuckets() {
        let buckets = [
            bucket(sourceId: "a", day: "2026-09-01", tokens: 10),
            bucket(sourceId: "b", day: "2026-09-01", tokens: 70)
        ]
        let sources = [registration("a"), registration("b")]
        let result = UsageAggregator.buildDays(
            buckets: buckets,
            query: query(sourceIds: ["a"]),
            sources: sources,
            now: now
        )
        XCTAssertEqual(result.heatmap[0].value, 10, "only the filtered source contributes")
        XCTAssertEqual(result.heatmap[0].sourceIds, ["a"])
    }

    // MARK: - Card/heatmap agreement

    /// The period card is computed from the same merged days, so it agrees
    /// with the heatmap sum by construction.
    func testPeriodCardAgreesWithHeatmapSum() {
        let buckets = (1...5).map { bucket(day: "2026-09-0\($0)", tokens: Double($0 * 10)) }
        let result = UsageAggregator.buildDays(
            buckets: buckets,
            query: query(),
            sources: [registration("primary-src")],
            now: makeDay("2026-08-01", "00:00:00") // before the range: no current-day partiality
        )
        let cards = UsageAggregator.buildCards(days: result, query: query(), sources: [registration("primary-src")], now: now)
        let sum = result.heatmap.compactMap(\.value).reduce(0, +)
        let period = cards.first { $0.id == "period_tokens" }
        XCTAssertEqual(period?.measure.value, sum)
        XCTAssertEqual(period?.measure.coverage, .complete)
        let activeDays = cards.first { $0.id == "activeDays" }
        XCTAssertEqual(activeDays?.measure.value, 5)
    }

    // MARK: - Helpers

    private func makeDay(_ day: String, _ time: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: "\(day)T\(time)Z")!
    }
}
