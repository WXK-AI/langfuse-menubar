import Foundation

/// Pure mapping from decoded Metrics API responses into `DailyMetrics`.
enum DailyMetricsAssembler {
    /// Build a daily metrics pack from parallel query responses.
    /// - Parameters:
    ///   - totals: Required multi-metric totals row (cost, tokens, count, latencies).
    ///   - models: Optional cost-by-model response. Pass `nil` when the models query
    ///     failed (non-fatal) so `topModels` is empty.
    ///   - levels: Optional count-by-level response. Pass `nil` when the level query
    ///     failed (non-fatal) so `errorCount` stays `nil`. Pass a decoded response
    ///     (even empty data) when the query succeeded so `errorCount` is `0` or a sum.
    static func assemble(
        totals: MetricsResponse,
        models: MetricsResponse?,
        levels: MetricsResponse?
    ) -> DailyMetrics {
        let first = totals.firstRow

        let topModels: [ModelCost] = {
            guard let models else { return [] }
            var candidates: [ModelCost] = []
            for row in models.data {
                // Never fabricate a zero cost when the measure is missing.
                guard let cost = row.sumTotalCost else { continue }
                let rawName = row.dimensionValue("providedModelName")?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                // Keep rows with cost even if name is blank so we don't waste top slots.
                let name = rawName.isEmpty ? "Unknown" : rawName
                candidates.append(ModelCost(name: name, cost: cost))
            }
            // Safety net if API order is wrong or client filtered out of order.
            candidates.sort { $0.cost > $1.cost }
            return Array(candidates.prefix(3))
        }()

        let errorCount: Double? = {
            guard let levels else { return nil }
            var total: Double = 0
            for row in levels.data {
                let level = row.dimensionValue("level")?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if level == "ERROR" {
                    total += row.countCount ?? 0
                }
            }
            return total
        }()

        return DailyMetrics(
            totalCost: first?.sumTotalCost,
            totalTokens: first?.sumTotalTokens,
            observationCount: first?.countCount,
            avgLatencyMs: first?.avgLatency,
            p95LatencyMs: first?.p95Latency,
            errorCount: errorCount,
            topModels: topModels
        )
    }
}
