import Foundation

/// Errors + total observation count sampled by the same count-by-level query.
/// The pair is only ever replaced together, so a displayed error rate can never
/// mix a new denominator with an older numerator (or vice versa).
struct HealthSample: Equatable, Sendable {
    /// Observations whose level is ERROR.
    let errorCount: Double
    /// Total observations across all returned level rows.
    let totalObservations: Double
    /// Start of the query window (inclusive).
    let windowStart: Date
    /// End of the query window (exclusive).
    let windowEnd: Date
    /// When this sample was successfully fetched.
    let sampledAt: Date

    /// Error fraction in `0...1`; `nil` when the window had no observations.
    var errorRate: Double? {
        guard totalObservations > 0 else { return nil }
        return errorCount / totalObservations
    }
}
