import Foundation

/// Which optional health thresholds are currently breached.
struct ThresholdWarnings: Equatable, Sendable {
    var costBreached: Bool
    var p95Breached: Bool
    var errorRateBreached: Bool

    var anyBreached: Bool {
        costBreached || p95Breached || errorRateBreached
    }

    static let none = ThresholdWarnings(
        costBreached: false,
        p95Breached: false,
        errorRateBreached: false
    )
}

/// Pure helper: compare daily metrics against optional warning thresholds.
/// Thresholds that are `nil` are disabled. Missing metric values never breach.
enum ThresholdEvaluator {
    /// - Parameters:
    ///   - metrics: Current daily snapshot metrics.
    ///   - dailyCostWarning: Absolute USD cost ceiling; breach when `totalCost >= threshold`.
    ///   - p95LatencyWarningMs: P95 latency ceiling in ms; breach when `p95LatencyMs >= threshold`.
    ///   - errorRateWarning: Error-rate ceiling as a **fraction** in `0...1` (UI shows percent);
    ///     breach when `errorRate >= threshold`.
    static func evaluate(
        metrics: DailyMetrics,
        dailyCostWarning: Double?,
        p95LatencyWarningMs: Double?,
        errorRateWarning: Double?
    ) -> ThresholdWarnings {
        let costBreached: Bool = {
            guard let threshold = dailyCostWarning, let cost = metrics.totalCost else { return false }
            return cost >= threshold
        }()

        let p95Breached: Bool = {
            guard let threshold = p95LatencyWarningMs, let p95 = metrics.p95LatencyMs else { return false }
            return p95 >= threshold
        }()

        let errorRateBreached: Bool = {
            guard let threshold = errorRateWarning, let rate = metrics.errorRate else { return false }
            return rate >= threshold
        }()

        return ThresholdWarnings(
            costBreached: costBreached,
            p95Breached: p95Breached,
            errorRateBreached: errorRateBreached
        )
    }
}
