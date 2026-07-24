import Foundation

/// Pure mapping from decoded Metrics API responses into `DailyMetrics`.
enum DailyMetricsAssembler {
    /// Build a daily metrics pack from parallel query responses.
    /// - Parameters:
    ///   - totals: Required multi-metric totals row (cost, tokens, count, latencies).
    ///   - models: Optional cost-by-model response. Pass `nil` when the models query
    ///     failed (non-fatal) or was not requested.
    ///   - levels: Optional count-by-level response. Pass `nil` when the level query
    ///     failed (non-fatal) or was not requested.
    ///   - includeBreakdown: When false, breakdown fields stay empty/nil and
    ///     per-section breakdown stamps are nil (caller should preserve prior breakdown).
    ///   - now: Timestamp stamped on totals (and each successful secondary section).
    ///   - compatibilityDegraded: True when totals came from the cost-only 400 fallback.
    static func assemble(
        totals: MetricsResponse,
        models: MetricsResponse?,
        levels: MetricsResponse?,
        includeBreakdown: Bool = true,
        now: Date = Date(),
        compatibilityDegraded: Bool = false
    ) -> DailyMetrics {
        let first = totals.firstRow

        guard includeBreakdown else {
            return DailyMetrics(
                totalCost: first?.sumTotalCost,
                totalTokens: first?.sumTotalTokens,
                observationCount: first?.countCount,
                avgLatencyMs: first?.avgLatency,
                p95LatencyMs: first?.p95Latency,
                errorCount: nil,
                topModels: [],
                totalsRefreshedAt: now,
                modelsRefreshedAt: nil,
                levelsRefreshedAt: nil,
                compatibilityDegraded: compatibilityDegraded,
                modelsQuerySucceeded: nil,
                levelsQuerySucceeded: nil
            )
        }

        let modelsOK = models != nil
        let levelsOK = levels != nil
        let topModels = models.map { Self.topModels(from: $0) } ?? []
        let errorCount: Double? = levels.map { Self.errorCount(from: $0) }

        return DailyMetrics(
            totalCost: first?.sumTotalCost,
            totalTokens: first?.sumTotalTokens,
            observationCount: first?.countCount,
            avgLatencyMs: first?.avgLatency,
            p95LatencyMs: first?.p95Latency,
            errorCount: errorCount,
            topModels: topModels,
            totalsRefreshedAt: now,
            modelsRefreshedAt: modelsOK ? now : nil,
            levelsRefreshedAt: levelsOK ? now : nil,
            compatibilityDegraded: compatibilityDegraded,
            modelsQuerySucceeded: modelsOK,
            levelsQuerySucceeded: levelsOK
        )
    }

    /// Assemble breakdown-only pack from models + levels responses.
    static func assembleBreakdown(
        models: MetricsResponse?,
        levels: MetricsResponse?,
        now: Date = Date()
    ) -> BreakdownMetrics {
        BreakdownMetrics(
            topModels: models.map { topModels(from: $0) } ?? [],
            errorCount: levels.map { errorCount(from: $0) },
            refreshedAt: now
        )
    }

    /// Merge a fetch result into previous metrics.
    /// - Totals always replace.
    /// - When `includeBreakdown` is false, prior topModels/errorCount/per-section stamps are kept.
    /// - When true: replace topModels only if models succeeded; errorCount only if levels succeeded.
    ///   Each section's timestamp updates only on that section's success.
    /// - `lastActivityAt` / `lastActivityRefreshedAt` are never overwritten here (updated separately).
    static func merge(
        previous: DailyMetrics,
        fetched: DailyMetrics,
        includeBreakdown: Bool,
        at date: Date = Date()
    ) -> DailyMetrics {
        var result = previous
        result.totalCost = fetched.totalCost
        result.totalTokens = fetched.totalTokens
        result.observationCount = fetched.observationCount
        result.avgLatencyMs = fetched.avgLatencyMs
        result.p95LatencyMs = fetched.p95LatencyMs
        result.totalsRefreshedAt = date
        result.compatibilityDegraded = fetched.compatibilityDegraded
        // Preserve prior last-activity; AppModel applies best-effort activity updates separately.

        guard includeBreakdown else {
            result.clearFetchMetadata()
            return result
        }

        let modelsOK = fetched.modelsQuerySucceeded == true
        let levelsOK = fetched.levelsQuerySucceeded == true

        if modelsOK {
            result.topModels = fetched.topModels
            result.modelsRefreshedAt = fetched.modelsRefreshedAt ?? date
        }
        if levelsOK {
            result.errorCount = fetched.errorCount
            result.levelsRefreshedAt = fetched.levelsRefreshedAt ?? date
        }
        result.clearFetchMetadata()
        return result
    }

    // MARK: - Private helpers

    private static func topModels(from models: MetricsResponse) -> [ModelCost] {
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
    }

    private static func errorCount(from levels: MetricsResponse) -> Double {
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
    }
}
