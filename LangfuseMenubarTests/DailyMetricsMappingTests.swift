import XCTest
@testable import LangfuseMenubar

final class DailyMetricsMappingTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testSparklineGapFillsSevenDaysOldestFirst() throws {
        let now = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{"sum_totalCost":"1"}]}"#.utf8))
        let sparkline = try MetricsResponseDecoder.decode(Data(#"{"data":[{"time_dimension":"2024-12-26","sum_totalCost":"2.5"},{"time_dimension":"2024-12-28T00:00:00.000Z","sum_totalCost":4}]}"#.utf8))

        let metrics = DailyMetricsAssembler.assemble(
            totals: totals,
            models: nil,
            levels: nil,
            sparkline: sparkline,
            includeBreakdown: true,
            now: now,
            calendar: utcCalendar
        )

        XCTAssertEqual(metrics.sparkline.count, 7)
        XCTAssertEqual(metrics.sparkline.map { $0.cost }, [2.5, 0, 4, 0, 0, 0, 0])
        XCTAssertEqual(
            metrics.sparkline.first?.day,
            utcCalendar.date(byAdding: .day, value: -6, to: utcCalendar.startOfDay(for: now))
        )
        XCTAssertEqual(metrics.sparkline.last?.day, utcCalendar.startOfDay(for: now))
        XCTAssertEqual(metrics.sparklineRefreshedAt, now)
        XCTAssertEqual(metrics.sparklineQuerySucceeded, true)
    }

    func testSparklineKeepsNilCostForReturnedDayButZeroFillsMissingDay() throws {
        let now = Date(timeIntervalSince1970: 1_735_689_600)
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{}]}"#.utf8))
        let sparkline = try MetricsResponseDecoder.decode(Data(#"{"data":[{"time_dimension":"2024-12-31","sum_totalCost":null}]}"#.utf8))

        let metrics = DailyMetricsAssembler.assemble(
            totals: totals,
            models: nil,
            levels: nil,
            sparkline: sparkline,
            now: now,
            calendar: utcCalendar
        )

        XCTAssertEqual(metrics.sparkline.count, 7)
        XCTAssertNil(metrics.sparkline[5].cost)
        XCTAssertEqual(metrics.sparkline[0].cost, 0)
    }

    func testSparklineQueryFailurePreservesPreviousDataOnMerge() throws {
        let previous = DailyMetrics(
            totalCost: 1,
            sparkline: [DailyCostPoint(day: Date(timeIntervalSince1970: 10), cost: 3)],
            sparklineRefreshedAt: Date(timeIntervalSince1970: 10)
        )
        let fetched = DailyMetrics(
            totalCost: 2,
            sparkline: [],
            sparklineQuerySucceeded: false
        )

        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: true,
            at: Date(timeIntervalSince1970: 20)
        )

        XCTAssertEqual(merged.sparkline, previous.sparkline)
        XCTAssertEqual(merged.sparklineRefreshedAt, previous.sparklineRefreshedAt)
        XCTAssertNil(merged.sparklineQuerySucceeded)
    }
    func testTopModelsCarryUsageWhenServerProvidesIt() throws {
        let modelsJSON = #"""
        {"data":[
            {"providedModelName":"gpt-4o","sum_totalCost":"0.90","sum_inputTokens":"12400","sum_outputTokens":3100,"sum_totalTokens":"15500","count_count":42},
            {"providedModelName":"legacy-row","sum_totalCost":0.40}
        ]}
        """#
        let totalsJSON = #"{"data":[{"sum_totalCost":"1.30"}]}"#

        let totals = try MetricsResponseDecoder.decode(Data(totalsJSON.utf8))
        let models = try MetricsResponseDecoder.decode(Data(modelsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: models, levels: nil)

        XCTAssertEqual(metrics.topModels.count, 2)
        let rich = metrics.topModels[0]
        XCTAssertEqual(rich.name, "gpt-4o")
        XCTAssertEqual(rich.inputTokens!, 12_400, accuracy: 0.0001)
        XCTAssertEqual(rich.outputTokens!, 3_100, accuracy: 0.0001)
        XCTAssertEqual(rich.totalTokens!, 15_500, accuracy: 0.0001)
        XCTAssertEqual(rich.observationCount!, 42, accuracy: 0.0001)
        // Cost-only rows keep nil usage — never fabricated zeros.
        let legacy = metrics.topModels[1]
        XCTAssertNil(legacy.inputTokens)
        XCTAssertNil(legacy.outputTokens)
        XCTAssertNil(legacy.totalTokens)
        XCTAssertNil(legacy.observationCount)
    }

    func testTopModelsCapIsFive() throws {
        let rows = (1...8)
            .map { #"{"providedModelName":"m\#($0)","sum_totalCost":\#($0)}"# }
            .joined(separator: ",")
        let models = try MetricsResponseDecoder.decode(Data(#"{"data":[\#(rows)]}"#.utf8))
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{"sum_totalCost":"36"}]}"#.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: models, levels: nil)

        XCTAssertEqual(metrics.topModels.map(\.name), ["m8", "m7", "m6", "m5", "m4"])
    }

    func testAssemblesFullPack() throws {
        let totalsJSON = #"{"data":[{"sum_totalCost":"1.42","sum_totalTokens":12400,"count_count":"37","avg_latency":412.5,"p95_latency":"980"}]}"#
        let modelsJSON = #"{"data":[{"providedModelName":"gpt-4o","sum_totalCost":"0.90"},{"providedModelName":"claude-3-5-sonnet","sum_totalCost":0.40},{"providedModelName":"gpt-4o-mini","sum_totalCost":"0.12"}]}"#
        let levelsJSON = #"{"data":[{"level":"DEFAULT","count_count":"30"},{"level":"ERROR","count_count":"3"},{"level":"WARNING","count_count":4}]}"#

        let totals = try MetricsResponseDecoder.decode(Data(totalsJSON.utf8))
        let models = try MetricsResponseDecoder.decode(Data(modelsJSON.utf8))
        let levels = try MetricsResponseDecoder.decode(Data(levelsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: models, levels: levels)

        XCTAssertEqual(metrics.totalCost!, 1.42, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalTokens!, 12_400, accuracy: 0.0001)
        XCTAssertEqual(metrics.observationCount!, 37, accuracy: 0.0001)
        XCTAssertEqual(metrics.avgLatencyMs!, 412.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.p95LatencyMs!, 980, accuracy: 0.0001)
        XCTAssertEqual(metrics.errorCount!, 3, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels.count, 3)
        XCTAssertEqual(metrics.topModels[0].name, "gpt-4o")
        XCTAssertEqual(metrics.topModels[0].cost, 0.90, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels[1].name, "claude-3-5-sonnet")
        XCTAssertEqual(metrics.topModels[2].name, "gpt-4o-mini")
        XCTAssertEqual(metrics.modelsQuerySucceeded, true)
        XCTAssertEqual(metrics.levelsQuerySucceeded, true)
        XCTAssertNotNil(metrics.breakdownRefreshedAt)
        XCTAssertNotNil(metrics.modelsRefreshedAt)
        XCTAssertNotNil(metrics.levelsRefreshedAt)
        XCTAssertEqual(metrics.modelsRefreshedAt, metrics.levelsRefreshedAt)
    }

    func testNilLevelsLeavesErrorCountNil() throws {
        let totalsJSON = #"{"data":[{"sum_totalCost":"0.5","sum_totalTokens":100,"count_count":"2","avg_latency":10,"p95_latency":20}]}"#
        let totals = try MetricsResponseDecoder.decode(Data(totalsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: nil, levels: nil)

        XCTAssertNil(metrics.errorCount)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertEqual(metrics.totalCost!, 0.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.modelsQuerySucceeded, false)
        XCTAssertEqual(metrics.levelsQuerySucceeded, false)
        XCTAssertNil(metrics.breakdownRefreshedAt)
    }

    func testNilModelsYieldsEmptyTopModels() throws {
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{"sum_totalCost":"1"}]}"#.utf8))
        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: nil, levels: nil)
        XCTAssertTrue(metrics.topModels.isEmpty)
    }

    func testEmptyLevelsYieldsZeroErrors() throws {
        let totalsJSON = #"{"data":[{"sum_totalCost":"0.1"}]}"#
        let levelsJSON = #"{"data":[{"level":"DEFAULT","count_count":"5"}]}"#
        let totals = try MetricsResponseDecoder.decode(Data(totalsJSON.utf8))
        let levels = try MetricsResponseDecoder.decode(Data(levelsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: nil, levels: levels)

        XCTAssertEqual(metrics.errorCount!, 0, accuracy: 0.0001)
        XCTAssertEqual(metrics.levelsQuerySucceeded, true)
    }

    func testEmptyTotalsData() throws {
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[]}"#.utf8))
        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: nil, levels: nil)
        XCTAssertNil(metrics.totalCost)
        XCTAssertNil(metrics.totalTokens)
        XCTAssertNil(metrics.observationCount)
        XCTAssertNil(metrics.avgLatencyMs)
        XCTAssertNil(metrics.p95LatencyMs)
    }

    func testTopModelsSkipsMissingCostUsesUnknownNameAndSorts() throws {
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{}]}"#.utf8))
        // Unordered costs; blank name with cost → Unknown; missing cost skipped.
        let modelsJSON = #"{"data":[{"providedModelName":"","sum_totalCost":"9"},{"providedModelName":"a","sum_totalCost":"1"},{"providedModelName":"missing"},{"providedModelName":"b","sum_totalCost":"2"},{"providedModelName":"c","sum_totalCost":"3"},{"providedModelName":"d","sum_totalCost":"4"}]}"#
        let models = try MetricsResponseDecoder.decode(Data(modelsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: models, levels: nil)
        // Sorted desc by cost; the "missing" row is skipped, all costed rows fit the cap of 5.
        XCTAssertEqual(metrics.topModels.map(\.name), ["Unknown", "d", "c", "b", "a"])
        XCTAssertEqual(metrics.topModels[0].cost, 9, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels[1].cost, 4, accuracy: 0.0001)
        XCTAssertEqual(metrics.topModels[2].cost, 3, accuracy: 0.0001)
    }

    func testUsageSnapshotTodayCostConvenience() {
        let metrics = DailyMetrics(totalCost: 2.25)
        let snapshot = UsageSnapshot(metrics: metrics, refreshedAt: Date(), hostString: "https://example.test")
        XCTAssertEqual(snapshot.todayCost!, 2.25, accuracy: 0.0001)
        XCTAssertEqual(UsageSnapshot.empty.todayCost, nil)
    }

    func testErrorRateComputation() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func metrics(
            observationCount: Double?,
            errorCount: Double?
        ) -> DailyMetrics {
            var m = DailyMetrics(observationCount: observationCount, errorCount: errorCount)
            if let errorCount, let observationCount {
                m.health = HealthSample(
                    errorCount: errorCount,
                    totalObservations: observationCount,
                    windowStart: now,
                    windowEnd: now,
                    sampledAt: now
                )
            }
            return m
        }

        // Normal: 3 / 100 = 0.03 — the pair comes from one sample.
        XCTAssertEqual(metrics(observationCount: 100, errorCount: 3).errorRate!, 0.03, accuracy: 0.000_000_1)

        // Zero errors still yields 0 rate when observations present.
        XCTAssertEqual(metrics(observationCount: 50, errorCount: 0).errorRate!, 0, accuracy: 0.000_000_1)

        // No health sample (level query unavailable) → nil rate, even with totals.
        XCTAssertNil(metrics(observationCount: 10, errorCount: nil).errorRate)
        XCTAssertNil(DailyMetrics(observationCount: 10, errorCount: 2).errorRate)

        // Zero observations → nil (avoid div by zero).
        var zeroObs = DailyMetrics(observationCount: 0, errorCount: 1)
        zeroObs.health = HealthSample(
            errorCount: 1,
            totalObservations: 0,
            windowStart: now,
            windowEnd: now,
            sampledAt: now
        )
        XCTAssertNil(zeroObs.errorRate)

        // Totals-only update can never move a previously sampled rate (the
        // 10/100 → totals-only 1,000 regression: the rate must not become 1%).
        var stale = DailyMetrics(observationCount: 100, errorCount: 10)
        stale.health = HealthSample(
            errorCount: 10,
            totalObservations: 100,
            windowStart: now,
            windowEnd: now,
            sampledAt: now
        )
        let afterTotalsOnly = DailyMetricsAssembler.merge(
            previous: stale,
            fetched: DailyMetrics(observationCount: 1_000, totalsRefreshedAt: now),
            includeBreakdown: false,
            at: now
        )
        XCTAssertEqual(afterTotalsOnly.observationCount, 1_000)
        XCTAssertEqual(afterTotalsOnly.errorRate!, 0.1, accuracy: 0.000_000_1)
    }

    func testAssembleTotalsOnlyLeavesBreakdownNil() throws {
        let totals = try MetricsResponseDecoder.decode(
            Data(#"{"data":[{"sum_totalCost":"1","sum_totalTokens":2,"count_count":"3","avg_latency":4,"p95_latency":5}]}"#.utf8)
        )
        let metrics = DailyMetricsAssembler.assemble(
            totals: totals,
            models: nil,
            levels: nil,
            includeBreakdown: false,
            now: Date(timeIntervalSince1970: 100)
        )
        XCTAssertEqual(metrics.totalCost!, 1, accuracy: 0.0001)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertNil(metrics.errorCount)
        XCTAssertNil(metrics.breakdownRefreshedAt)
        XCTAssertEqual(metrics.totalsRefreshedAt, Date(timeIntervalSince1970: 100))
    }

    func testMergePreservesBreakdownWhenTotalsOnly() throws {
        let previous = DailyMetrics(
            totalCost: 1,
            totalTokens: 10,
            observationCount: 2,
            avgLatencyMs: 5,
            p95LatencyMs: 9,
            errorCount: 3,
            topModels: [ModelCost(name: "gpt-4o", cost: 1.0)],
            totalsRefreshedAt: Date(timeIntervalSince1970: 50),
            breakdownRefreshedAt: Date(timeIntervalSince1970: 50)
        )
        let fetched = DailyMetrics(
            totalCost: 9,
            totalTokens: 99,
            observationCount: 8,
            avgLatencyMs: 1,
            p95LatencyMs: 2,
            errorCount: nil,
            topModels: [],
            totalsRefreshedAt: Date(timeIntervalSince1970: 200),
            breakdownRefreshedAt: nil
        )

        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: false,
            at: Date(timeIntervalSince1970: 200)
        )

        XCTAssertEqual(merged.totalCost!, 9, accuracy: 0.0001)
        XCTAssertEqual(merged.totalTokens!, 99, accuracy: 0.0001)
        XCTAssertEqual(merged.errorCount!, 3, accuracy: 0.0001)
        XCTAssertEqual(merged.topModels.map(\.name), ["gpt-4o"])
        XCTAssertEqual(merged.breakdownRefreshedAt, Date(timeIntervalSince1970: 50))
        XCTAssertEqual(merged.totalsRefreshedAt, Date(timeIntervalSince1970: 200))
    }

    func testMergePartialBreakdownKeepsPriorOnSecondaryFailure() throws {
        let previous = DailyMetrics(
            totalCost: 1,
            errorCount: 7,
            topModels: [ModelCost(name: "kept", cost: 2)],
            totalsRefreshedAt: Date(timeIntervalSince1970: 10),
            modelsRefreshedAt: Date(timeIntervalSince1970: 10),
            levelsRefreshedAt: Date(timeIntervalSince1970: 10)
        )
        // Models failed, levels succeeded with 0 errors.
        let fetched = DailyMetrics(
            totalCost: 5,
            errorCount: 0,
            topModels: [],
            totalsRefreshedAt: Date(timeIntervalSince1970: 300),
            modelsRefreshedAt: nil,
            levelsRefreshedAt: Date(timeIntervalSince1970: 300),
            modelsQuerySucceeded: false,
            levelsQuerySucceeded: true
        )

        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: true,
            at: Date(timeIntervalSince1970: 300)
        )

        XCTAssertEqual(merged.totalCost!, 5, accuracy: 0.0001)
        XCTAssertEqual(merged.topModels.map(\.name), ["kept"])
        XCTAssertEqual(merged.errorCount!, 0, accuracy: 0.0001)
        // Only levels stamp advances; models stays prior → combined min stays prior.
        XCTAssertEqual(merged.modelsRefreshedAt, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(merged.levelsRefreshedAt, Date(timeIntervalSince1970: 300))
        XCTAssertEqual(merged.breakdownRefreshedAt, Date(timeIntervalSince1970: 10))
        XCTAssertNil(merged.modelsQuerySucceeded)
        XCTAssertNil(merged.levelsQuerySucceeded)
    }

    func testSnapshotMergeIndependentTimestamps() {
        var snapshot = UsageSnapshot(
            metrics: DailyMetrics(
                totalCost: 1,
                errorCount: 2,
                topModels: [ModelCost(name: "m", cost: 1)],
                totalsRefreshedAt: Date(timeIntervalSince1970: 10),
                breakdownRefreshedAt: Date(timeIntervalSince1970: 10)
            ),
            refreshedAt: Date(timeIntervalSince1970: 10),
            hostString: "https://a.test"
        )

        let totalsOnly = DailyMetrics(
            totalCost: 3,
            totalTokens: 30,
            observationCount: 4,
            avgLatencyMs: 6,
            p95LatencyMs: 7,
            totalsRefreshedAt: Date(timeIntervalSince1970: 100)
        )

        snapshot.mergeFetchResult(
            totalsOnly,
            includeBreakdown: false,
            hostString: "https://b.test",
            at: Date(timeIntervalSince1970: 100)
        )

        XCTAssertEqual(snapshot.refreshedAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(snapshot.totalsRefreshedAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(snapshot.breakdownRefreshedAt, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(snapshot.metrics.topModels.map(\.name), ["m"])
        XCTAssertEqual(snapshot.metrics.errorCount!, 2, accuracy: 0.0001)
        XCTAssertEqual(snapshot.metrics.totalCost!, 3, accuracy: 0.0001)
        XCTAssertEqual(snapshot.hostString, "https://b.test")
    }

    func testMergePreservesLastActivity() {
        let activity = Date(timeIntervalSince1970: 42)
        let activityRefresh = Date(timeIntervalSince1970: 43)
        let previous = DailyMetrics(
            totalCost: 1,
            totalsRefreshedAt: Date(timeIntervalSince1970: 10),
            lastActivityAt: activity,
            lastActivityRefreshedAt: activityRefresh
        )
        let fetched = DailyMetrics(
            totalCost: 9,
            totalsRefreshedAt: Date(timeIntervalSince1970: 200)
        )
        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: false,
            at: Date(timeIntervalSince1970: 200)
        )
        XCTAssertEqual(merged.totalCost!, 9, accuracy: 0.0001)
        XCTAssertEqual(merged.lastActivityAt, activity)
        XCTAssertEqual(merged.lastActivityRefreshedAt, activityRefresh)
    }

    func testAssemblePerSectionTimestamps() throws {
        let totals = try MetricsResponseDecoder.decode(
            Data(#"{"data":[{"sum_totalCost":"1"}]}"#.utf8)
        )
        let models = try MetricsResponseDecoder.decode(
            Data(#"{"data":[{"providedModelName":"m","sum_totalCost":"1"}]}"#.utf8)
        )
        let now = Date(timeIntervalSince1970: 500)

        let both = DailyMetricsAssembler.assemble(
            totals: totals,
            models: models,
            levels: nil,
            includeBreakdown: true,
            now: now
        )
        XCTAssertEqual(both.modelsRefreshedAt, now)
        XCTAssertNil(both.levelsRefreshedAt)
        XCTAssertEqual(both.breakdownRefreshedAt, now)
        XCTAssertEqual(both.modelsQuerySucceeded, true)
        XCTAssertEqual(both.levelsQuerySucceeded, false)

        let levels = try MetricsResponseDecoder.decode(
            Data(#"{"data":[{"level":"ERROR","count_count":"2"}]}"#.utf8)
        )
        let levelsOnly = DailyMetricsAssembler.assemble(
            totals: totals,
            models: nil,
            levels: levels,
            includeBreakdown: true,
            now: now
        )
        XCTAssertNil(levelsOnly.modelsRefreshedAt)
        XCTAssertEqual(levelsOnly.levelsRefreshedAt, now)
        XCTAssertEqual(levelsOnly.breakdownRefreshedAt, now)
    }

    func testMergeUpdatesOnlySucceededSectionTimestamp() throws {
        let previous = DailyMetrics(
            totalCost: 1,
            errorCount: 7,
            topModels: [ModelCost(name: "kept", cost: 2)],
            totalsRefreshedAt: Date(timeIntervalSince1970: 10),
            modelsRefreshedAt: Date(timeIntervalSince1970: 10),
            levelsRefreshedAt: Date(timeIntervalSince1970: 10)
        )
        let fetched = DailyMetrics(
            totalCost: 5,
            errorCount: 0,
            topModels: [],
            totalsRefreshedAt: Date(timeIntervalSince1970: 300),
            modelsRefreshedAt: nil,
            levelsRefreshedAt: Date(timeIntervalSince1970: 300),
            modelsQuerySucceeded: false,
            levelsQuerySucceeded: true
        )

        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: true,
            at: Date(timeIntervalSince1970: 300)
        )

        XCTAssertEqual(merged.topModels.map(\.name), ["kept"])
        XCTAssertEqual(merged.modelsRefreshedAt, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(merged.levelsRefreshedAt, Date(timeIntervalSince1970: 300))
        XCTAssertEqual(merged.errorCount!, 0, accuracy: 0.0001)
        // breakdownRefreshedAt = min(models, levels)
        XCTAssertEqual(merged.breakdownRefreshedAt, Date(timeIntervalSince1970: 10))
    }

    func testInvalidMetricStringPropagatesAsMalformed() {
        let bad = Data(#"{"data":[{"sum_totalCost":"not-a-number"}]}"#.utf8)
        XCTAssertThrowsError(try MetricsResponseDecoder.decode(bad)) { error in
            guard let appError = error as? AppError,
                  case .malformedResponse = appError else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testCompatibilityDegradedFlagPreservedOnMerge() {
        let previous = DailyMetrics(totalCost: 1, totalsRefreshedAt: Date(timeIntervalSince1970: 1))
        let fetched = DailyMetrics(
            totalCost: 2,
            totalsRefreshedAt: Date(timeIntervalSince1970: 2),
            compatibilityDegraded: true
        )
        let merged = DailyMetricsAssembler.merge(
            previous: previous,
            fetched: fetched,
            includeBreakdown: false,
            at: Date(timeIntervalSince1970: 2)
        )
        XCTAssertTrue(merged.compatibilityDegraded)
    }
}
