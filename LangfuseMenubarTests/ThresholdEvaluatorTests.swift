import XCTest
@testable import LangfuseMenubar

final class ThresholdEvaluatorTests: XCTestCase {
    func testNoThresholdsNeverBreaches() {
        let metrics = DailyMetrics(
            totalCost: 100,
            observationCount: 10,
            p95LatencyMs: 5_000,
            errorCount: 5
        )
        let warnings = ThresholdEvaluator.evaluate(
            metrics: metrics,
            dailyCostWarning: nil,
            p95LatencyWarningMs: nil,
            errorRateWarning: nil
        )
        XCTAssertEqual(warnings, .none)
        XCTAssertFalse(warnings.anyBreached)
    }

    func testCostBreachedAtOrAbove() {
        let metrics = DailyMetrics(totalCost: 10)
        XCTAssertTrue(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: 10,
                p95LatencyWarningMs: nil,
                errorRateWarning: nil
            ).costBreached
        )
        XCTAssertTrue(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: 9.99,
                p95LatencyWarningMs: nil,
                errorRateWarning: nil
            ).costBreached
        )
        XCTAssertFalse(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: 10.01,
                p95LatencyWarningMs: nil,
                errorRateWarning: nil
            ).costBreached
        )
    }

    func testMissingMetricDoesNotBreach() {
        let metrics = DailyMetrics(totalCost: nil, p95LatencyMs: nil, errorCount: nil)
        let warnings = ThresholdEvaluator.evaluate(
            metrics: metrics,
            dailyCostWarning: 1,
            p95LatencyWarningMs: 100,
            errorRateWarning: 0.01
        )
        XCTAssertFalse(warnings.costBreached)
        XCTAssertFalse(warnings.p95Breached)
        XCTAssertFalse(warnings.errorRateBreached)
    }

    func testP95Breached() {
        let metrics = DailyMetrics(p95LatencyMs: 1_200)
        XCTAssertTrue(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: nil,
                p95LatencyWarningMs: 1_000,
                errorRateWarning: nil
            ).p95Breached
        )
        XCTAssertFalse(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: nil,
                p95LatencyWarningMs: 1_500,
                errorRateWarning: nil
            ).p95Breached
        )
    }

    func testErrorRateBreachedUsesFraction() {
        // 3 errors / 100 obs = 0.03
        let metrics = DailyMetrics(observationCount: 100, errorCount: 3)
        XCTAssertTrue(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: nil,
                p95LatencyWarningMs: nil,
                errorRateWarning: 0.03
            ).errorRateBreached
        )
        XCTAssertFalse(
            ThresholdEvaluator.evaluate(
                metrics: metrics,
                dailyCostWarning: nil,
                p95LatencyWarningMs: nil,
                errorRateWarning: 0.05
            ).errorRateBreached
        )
    }

    func testAnyBreachedTrueWhenOneFires() {
        let metrics = DailyMetrics(totalCost: 5, observationCount: 10, p95LatencyMs: 10, errorCount: 0)
        let warnings = ThresholdEvaluator.evaluate(
            metrics: metrics,
            dailyCostWarning: 1,
            p95LatencyWarningMs: 10_000,
            errorRateWarning: 0.5
        )
        XCTAssertTrue(warnings.costBreached)
        XCTAssertFalse(warnings.p95Breached)
        XCTAssertFalse(warnings.errorRateBreached)
        XCTAssertTrue(warnings.anyBreached)
    }
}
