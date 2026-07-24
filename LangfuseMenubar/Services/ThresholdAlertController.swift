import Foundation

/// Session-scoped set of threshold alerts currently considered active (breached).
struct ThresholdAlertState: Equatable, Sendable {
    var activeAlerts: Set<ThresholdAlert>

    static let empty = ThresholdAlertState(activeAlerts: [])
}

/// Pure edge-triggered evaluator: fire only when a breach **starts**, clear when recovered.
enum ThresholdAlertEvaluator {
    /// Diff previous active alerts vs current warnings.
    /// - Returns:
    ///   - `fire`: newly breached (not previously active)
    ///   - `clear`: previously active, now recovered
    ///   - `active`: full set currently breached
    static func transitions(
        previous: Set<ThresholdAlert>,
        warnings: ThresholdWarnings
    ) -> (fire: [ThresholdAlert], clear: [ThresholdAlert], active: Set<ThresholdAlert>) {
        let active = Self.alerts(from: warnings)
        let fire = Array(active.subtracting(previous)).sorted()
        let clear = Array(previous.subtracting(active)).sorted()
        return (fire, clear, active)
    }

    /// Map warning flags → alert kinds.
    static func alerts(from warnings: ThresholdWarnings) -> Set<ThresholdAlert> {
        var set = Set<ThresholdAlert>()
        if warnings.costBreached { set.insert(.cost) }
        if warnings.p95Breached { set.insert(.p95Latency) }
        if warnings.errorRateBreached { set.insert(.errorRate) }
        return set
    }
}
