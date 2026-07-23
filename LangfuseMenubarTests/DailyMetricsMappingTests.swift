import XCTest
@testable import LangfuseMenubar

final class DailyMetricsMappingTests: XCTestCase {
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
    }

    func testNilLevelsLeavesErrorCountNil() throws {
        let totalsJSON = #"{"data":[{"sum_totalCost":"0.5","sum_totalTokens":100,"count_count":"2","avg_latency":10,"p95_latency":20}]}"#
        let totals = try MetricsResponseDecoder.decode(Data(totalsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: nil, levels: nil)

        XCTAssertNil(metrics.errorCount)
        XCTAssertTrue(metrics.topModels.isEmpty)
        XCTAssertEqual(metrics.totalCost!, 0.5, accuracy: 0.0001)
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

    func testTopModelsSkipsMissingCostUsesUnknownNameCapsAtThreeAndSorts() throws {
        let totals = try MetricsResponseDecoder.decode(Data(#"{"data":[{}]}"#.utf8))
        // Unordered costs; blank name with cost → Unknown; missing cost skipped; cap 3 after filter.
        let modelsJSON = #"{"data":[{"providedModelName":"","sum_totalCost":"9"},{"providedModelName":"a","sum_totalCost":"1"},{"providedModelName":"missing"},{"providedModelName":"b","sum_totalCost":"2"},{"providedModelName":"c","sum_totalCost":"3"},{"providedModelName":"d","sum_totalCost":"4"}]}"#
        let models = try MetricsResponseDecoder.decode(Data(modelsJSON.utf8))

        let metrics = DailyMetricsAssembler.assemble(totals: totals, models: models, levels: nil)
        // Sorted desc by cost: Unknown(9), d(4), c(3) — a/b dropped by cap.
        XCTAssertEqual(metrics.topModels.map(\.name), ["Unknown", "d", "c"])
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
}
