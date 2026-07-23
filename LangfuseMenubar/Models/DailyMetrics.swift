import Foundation

/// Aggregated usage metrics for the local calendar day.
struct DailyMetrics: Equatable, Sendable {
    var totalCost: Double?
    var totalTokens: Double?
    var observationCount: Double?
    var avgLatencyMs: Double?
    var p95LatencyMs: Double?
    var errorCount: Double?
    var topModels: [ModelCost]

    init(
        totalCost: Double? = nil,
        totalTokens: Double? = nil,
        observationCount: Double? = nil,
        avgLatencyMs: Double? = nil,
        p95LatencyMs: Double? = nil,
        errorCount: Double? = nil,
        topModels: [ModelCost] = []
    ) {
        self.totalCost = totalCost
        self.totalTokens = totalTokens
        self.observationCount = observationCount
        self.avgLatencyMs = avgLatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.errorCount = errorCount
        self.topModels = topModels
    }

    static let empty = DailyMetrics()
}

/// One entry in the top-models-by-cost list.
struct ModelCost: Equatable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let cost: Double
}
