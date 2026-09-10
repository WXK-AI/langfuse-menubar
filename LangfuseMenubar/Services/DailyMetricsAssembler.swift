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
    ///   - sparkline: Optional time-dimension response. Pass `nil` when it failed.
    ///   - includeBreakdown: When false, breakdown fields stay empty/nil and
    ///     per-section breakdown stamps are nil (caller should preserve prior breakdown).
    ///   - now: Timestamp stamped on totals (and each successful secondary section).
    ///   - compatibilityDegraded: True when totals came from the cost-only 400 fallback.
    static func assemble(
        totals: MetricsResponse,
        models: MetricsResponse?,
        levels: MetricsResponse?,
        sparkline: MetricsResponse? = nil,
        includeBreakdown: Bool = true,
        now: Date = Date(),
        compatibilityDegraded: Bool = false,
        calendar: Calendar = .current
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
                sparkline: [],
                totalsRefreshedAt: now,
                modelsRefreshedAt: nil,
                levelsRefreshedAt: nil,
                sparklineRefreshedAt: nil,
                compatibilityDegraded: compatibilityDegraded,
                modelsQuerySucceeded: nil,
                levelsQuerySucceeded: nil,
                sparklineQuerySucceeded: nil
            )
        }

        let modelsOK = models != nil
        let levelsOK = levels != nil
        let sparklineOK = sparkline != nil
        let topModels = models.map { Self.topModels(from: $0) } ?? []
        let bounds = DateRangeCalculator.localDayBounds(now: now, calendar: calendar)
        let health: HealthSample? = levels.flatMap {
            Self.healthSample(
                from: $0,
                windowStart: bounds.start,
                windowEnd: bounds.end,
                sampledAt: now
            )
        }
        let sparklinePoints = sparkline.map {
            Self.dailyCostPoints(from: $0, now: now, calendar: calendar)
        } ?? []

        return DailyMetrics(
            totalCost: first?.sumTotalCost,
            totalTokens: first?.sumTotalTokens,
            observationCount: first?.countCount,
            avgLatencyMs: first?.avgLatency,
            p95LatencyMs: first?.p95Latency,
            errorCount: health?.errorCount,
            topModels: topModels,
            sparkline: sparklinePoints,
            totalsRefreshedAt: now,
            modelsRefreshedAt: modelsOK ? now : nil,
            levelsRefreshedAt: levelsOK ? now : nil,
            sparklineRefreshedAt: sparklineOK ? now : nil,
            health: health,
            compatibilityDegraded: compatibilityDegraded,
            modelsQuerySucceeded: modelsOK,
            levelsQuerySucceeded: levelsOK,
            sparklineQuerySucceeded: sparklineOK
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
        let sparklineOK = fetched.sparklineQuerySucceeded == true

        if modelsOK {
            result.topModels = fetched.topModels
            result.modelsRefreshedAt = fetched.modelsRefreshedAt ?? date
        }
        if levelsOK {
            result.errorCount = fetched.errorCount
            result.health = fetched.health
            result.levelsRefreshedAt = fetched.levelsRefreshedAt ?? date
        }
        if sparklineOK {
            result.sparkline = fetched.sparkline
            result.sparklineRefreshedAt = fetched.sparklineRefreshedAt ?? date
        }
        result.clearFetchMetadata()
        return result
    }

    /// Build a health sample from the count-by-level response: ERROR tally and
    /// total observations come from the same rows, so the pair is always
    /// consistent. Rows with a blank/missing level are excluded from the total
    /// (the default level is non-error); malformed numeric rows make the whole
    /// sample invalid rather than manufacturing zero errors.
    static func healthSample(
        from levels: MetricsResponse,
        windowStart: Date,
        windowEnd: Date,
        sampledAt: Date
    ) -> HealthSample? {
        var errorCount: Double = 0
        var total: Double = 0
        for row in levels.data {
            let level = row.dimensionValue("level")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased() ?? ""
            guard !level.isEmpty, let count = row.countCount else { return nil }
            total += count
            if level == "ERROR" {
                errorCount += count
            }
        }
        return HealthSample(
            errorCount: errorCount,
            totalObservations: total,
            windowStart: windowStart,
            windowEnd: windowEnd,
            sampledAt: sampledAt
        )
    }

    // MARK: - Section helpers (public for the sectioned fetch path)

    /// Top-models list from a cost-by-model response (enriched or legacy).
    static func modelCosts(from models: MetricsResponse) -> [ModelCost] {
        topModels(from: models)
    }

    /// Seven-day sparkline points from a time-dimension response.
    static func sparklinePoints(
        from response: MetricsResponse,
        now: Date,
        calendar: Calendar
    ) -> [DailyCostPoint] {
        dailyCostPoints(from: response, now: now, calendar: calendar)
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
            candidates.append(
                ModelCost(
                    name: name,
                    cost: cost,
                    inputTokens: row.sumInputTokens,
                    outputTokens: row.sumOutputTokens,
                    totalTokens: row.sumTotalTokens,
                    observationCount: row.countCount
                )
            )
        }
        // Safety net if API order is wrong or client filtered out of order.
        candidates.sort { $0.cost > $1.cost }
        return Array(candidates.prefix(5))
    }

    private static func dailyCostPoints(
        from response: MetricsResponse,
        now: Date,
        calendar: Calendar
    ) -> [DailyCostPoint] {
        let today = calendar.startOfDay(for: now)
        let days = (0..<7).compactMap {
            calendar.date(byAdding: .day, value: $0 - 6, to: today)
        }
        var costsByDay: [Date: Double] = [:]
        var nilCostDays: Set<Date> = []
        var validRowCount = 0

        for row in response.data {
            guard let rawDay = row.timeDimensionValue,
                  let day = Self.localDay(for: rawDay, calendar: calendar),
                  days.contains(day) else { continue }
            validRowCount += 1
            if let cost = row.sumTotalCost {
                costsByDay[day] = cost
                nilCostDays.remove(day)
            } else if costsByDay[day] == nil {
                nilCostDays.insert(day)
            }
        }

        // A successful empty response means no history to show. A non-empty response
        // gets a complete seven-day window with missing days zero-filled.
        guard validRowCount > 0 else { return [] }
        return days.map { day in
            let cost = costsByDay[day] ?? (nilCostDays.contains(day) ? nil : 0)
            return DailyCostPoint(day: day, cost: cost)
        }
    }

    private static func localDay(for rawValue: String, calendar: Calendar) -> Date? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count == 10 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            if let date = formatter.date(from: value) {
                return calendar.startOfDay(for: date)
            }
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return calendar.startOfDay(for: date)
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value).map { calendar.startOfDay(for: $0) }
    }
}
