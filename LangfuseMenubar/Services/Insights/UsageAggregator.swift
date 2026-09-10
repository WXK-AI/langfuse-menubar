import Foundation

/// Pure aggregation over stored day buckets and events into contract-level
/// heatmap/trend/cards/breakdowns. Timezone-safe: days are keyed by the
/// provider's bucket day when the bucket's semantics are source-defined, and
/// by regrouping event timestamps only when original event times exist.
enum UsageAggregator {
    /// Build heatmap + trend days for the query from stored day buckets.
    ///
    /// Semantics: a provider day bucket carries its own `day` label and
    /// timezone. Buckets whose timezone is nil (unknown) remain source-defined:
    /// they map onto the same calendar day string, and the aggregation notes
    /// that reaggregation was not performed. Event-level regrouping happens
    /// only where events exist (not from buckets).
    static func buildDays(
        buckets: [ProviderDayBucket],
        query: InsightsQuery,
        selectedSources: Set<String>,
        currentDayPartial: Bool
    ) -> (heatmap: [HeatmapDay], trend: [UsageTrendPoint]) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        guard let zone = TimeZone(identifier: query.timeZone) else { return ([], []) }
        calendar.timeZone = zone

        let dayFormatter = DateFormatter()
        dayFormatter.locale = calendar.locale
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = zone
        dayFormatter.dateFormat = "yyyy-MM-dd"

        // All calendar days in the inclusive query range, in order.
        var dayStrings: [String] = []
        var cursor = dayFormatter.date(from: query.startDay)
        while let day = cursor, dayFormatter.string(from: day) <= query.endDay {
            dayStrings.append(dayFormatter.string(from: day))
            cursor = calendar.date(byAdding: .day, value: 1, to: day)
        }

        // Sum the selected metric per day across primary sources.
        // Overlap rule: only `primary`-policy sources contribute to combined
        // totals; supplemental sources contribute attribution only. The
        // caller resolves policies; here every bucket is presumed primary.
        var valueByDay: [String: Double] = [:]
        var sourcesByDay: [String: Set<String>] = [:]
        var coverageByDay: [String: Set<InsightsCoverage>] = [:]

        let metricKey: UsageMetricKey
        switch query.metric {
        case .tokens: metricKey = .totalTokens
        case .requests: metricKey = .requests
        case .turns: metricKey = .turns
        case .sessions: metricKey = .sessions
        }

        for bucket in buckets where selectedSources.contains(bucket.sourceId) {
            guard dayStrings.contains(bucket.day) else { continue }
            guard let measure = bucket.metrics[metricKey], let value = measure.value else {
                // The bucket exists but this metric is unavailable for it:
                // mark the day at most partial, never zero.
                coverageByDay[bucket.day, default: []].insert(.partial)
                continue
            }
            valueByDay[bucket.day, default: 0] += value
            sourcesByDay[bucket.day, default: []].insert(bucket.sourceId)
            coverageByDay[bucket.day, default: []].insert(measure.coverage.contractCoverage)
        }

        let todayString = dayFormatter.string(from: Date())
        var heatmap: [HeatmapDay] = []
        var trend: [UsageTrendPoint] = []
        for day in dayStrings {
            let contributing = sourcesByDay[day] ?? []
            if contributing.isEmpty {
                // Unknown for all selected sources: unavailable, null. This
                // is distinct from a measured zero and never implies absence.
                heatmap.append(HeatmapDay(day: day, value: nil, coverage: .unavailable, sourceIds: []))
                trend.append(UsageTrendPoint(day: day, value: nil, coverage: .unavailable, sourceIds: []))
            } else {
                let coverages = coverageByDay[day] ?? []
                // Any partial coverage makes the day partial; the current day
                // is partial by nature (the day is still running).
                var coverage: InsightsCoverage = coverages.contains(.partial) || (day == todayString && currentDayPartial)
                    ? .partial
                    : .complete
                if coverages.contains(.unavailable) { coverage = .partial }
                let value = valueByDay[day] ?? 0
                heatmap.append(HeatmapDay(day: day, value: value, coverage: coverage, sourceIds: contributing.sorted()))
                trend.append(UsageTrendPoint(day: day, value: value, coverage: coverage, sourceIds: contributing.sorted()))
            }
        }
        return (heatmap, trend)
    }

    /// Summary cards for a period. Totals are computed from the same merged
    /// days the heatmap uses, so cards/heatmap/trend agree by construction.
    /// Current-day values are partial; missing data is unavailable, not zero.
    static func buildCards(
        heatmapDays: [HeatmapDay],
        query: InsightsQuery,
        sources: [SourceRegistration],
        todayCostBasis: InsightsBasis
    ) -> [InsightsCard] {
        let primarySourceIds = sources.filter { $0.overlapPolicy == .primary }.map(\.sourceId)
        let todayString = todayDayString(query: query)
        let periodValue = heatmapDays.compactMap(\.value).reduce(0, +)
        let activeDays = heatmapDays.filter { ($0.value ?? 0) > 0 }.count

        var cards: [InsightsCard] = []
        let todayDay = heatmapDays.first { $0.day == todayString }
        cards.append(InsightsCard(
            id: "today_" + query.metric.rawValue,
            title: "Today's " + query.metric.rawValue,
            measure: InsightsMeasure(
                value: todayDay?.value,
                unit: contractUnit(for: query.metric),
                basis: .reported,
                coverage: todayDay?.coverage ?? .unavailable
            ),
            sourceIds: todayDay?.sourceIds ?? [],
            detail: nil
        ))
        cards.append(InsightsCard(
            id: "period_" + query.metric.rawValue,
            title: query.metric.rawValue.capitalized + " in selected period",
            measure: InsightsMeasure(
                value: periodValue,
                unit: contractUnit(for: query.metric),
                basis: .reported,
                coverage: heatmapDays.allSatisfy { $0.coverage == .complete } ? .complete : .partial
            ),
            sourceIds: primarySourceIds,
            detail: nil
        ))
        cards.append(InsightsCard(
            id: "activeDays",
            title: "Observed active days",
            measure: InsightsMeasure(
                value: Double(activeDays),
                unit: .days,
                basis: .observed,
                // Active days are only "complete" when every day in the range
                // was observed (no unavailable days).
                coverage: heatmapDays.allSatisfy { $0.coverage != .unavailable } ? .complete : .partial
            ),
            sourceIds: primarySourceIds,
            detail: "Days with recorded usage; not a productivity score."
        ))
        return cards
    }

    static func contractUnit(for metric: InsightsMetric) -> InsightsUnit {
        switch metric {
        case .tokens: return .tokens
        case .requests: return .requests
        case .turns: return .turns
        case .sessions: return .sessions
        }
    }

    private static func todayDayString(query: InsightsQuery) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: query.timeZone) ?? .current
        let formatter = DateFormatter()
        formatter.locale = calendar.locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
