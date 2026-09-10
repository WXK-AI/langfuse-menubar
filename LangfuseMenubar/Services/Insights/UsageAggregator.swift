import Foundation

/// Pure aggregation over stored day buckets into contract-level
/// heatmap/trend/cards. Timezone-safe: query days come from the reporting
/// timezone; provider bucket `day` labels are only compared within that same
/// calendar system, and a bucket whose timezone is unknown stays
/// source-defined (never relabeled as local time).
///
/// Overlap rules (contract): only `primary`-policy sources contribute to
/// combined totals. `supplemental` sources contribute attribution only — they
/// never add to day values. `unresolved` overlap is excluded from totals and
/// reported so the UI can show a coverage explanation; it is never summed
/// blindly.
enum UsageAggregator {
    /// Result of day aggregation over one query.
    struct AggregatedDays {
        var heatmap: [HeatmapDay]
        var trend: [UsageTrendPoint]
        /// Sources with data in range whose overlap is unresolved (excluded
        /// from totals; the snapshot should carry a coverage note).
        var unresolvedSourceIds: Set<String>
        /// Sources with data in range that are supplemental (attribution only).
        var supplementalSourceIds: Set<String>
    }

    /// Build heatmap + trend days for the query from stored day buckets.
    ///
    /// - Parameters:
    ///   - now: injected clock — drives the "today" (partial) determination.
    ///   - sources: registrations supplying each source's overlap policy.
    static func buildDays(
        buckets: [ProviderDayBucket],
        query: InsightsQuery,
        sources: [SourceRegistration],
        now: Date,
        currentDayPartial: Bool = true
    ) -> AggregatedDays {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        guard let zone = TimeZone(identifier: query.timeZone) else {
            return AggregatedDays(heatmap: [], trend: [], unresolvedSourceIds: [], supplementalSourceIds: [])
        }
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

        let policies: [String: OverlapPolicy] = Dictionary(
            uniqueKeysWithValues: sources.map { ($0.sourceId, $0.overlapPolicy) }
        )
        let queryFilter = Set(query.sourceIds)

        let metricKey = metricKeyFor(query.metric)

        var valueByDay: [String: Double] = [:]
        var valuedSourcesByDay: [String: Set<String>] = [:]
        var presentWithoutValueByDay: [String: Set<String>] = [:]
        var coverageByDay: [String: Set<InsightsCoverage>] = [:]
        var unresolvedSources: Set<String> = []
        var supplementalSources: Set<String> = []
        var sourcesWithData = Set<String>()

        for bucket in buckets {
            // Query filter: an explicit sourceIds list restricts the query.
            if !queryFilter.isEmpty, !queryFilter.contains(bucket.sourceId) {
                continue
            }
            guard dayStrings.contains(bucket.day) else { continue }
            sourcesWithData.insert(bucket.sourceId)
            let policy = policies[bucket.sourceId] ?? .unresolved

            // A bucket present without this metric (or with a nil value) is
            // *unknown for the metric*: it contributes no value. If other
            // sources valued that day, their day coverage becomes partial;
            // if nothing valued it, the day is unavailable — never zero.
            guard let measure = bucket.metrics[metricKey] else {
                if policy == .primary {
                    presentWithoutValueByDay[bucket.day, default: []].insert(bucket.sourceId)
                }
                continue
            }
            switch policy {
            case .primary:
                if let value = measure.value {
                    valueByDay[bucket.day, default: 0] += value
                    valuedSourcesByDay[bucket.day, default: []].insert(bucket.sourceId)
                    coverageByDay[bucket.day, default: []].insert(measure.coverage.contractCoverage)
                } else {
                    presentWithoutValueByDay[bucket.day, default: []].insert(bucket.sourceId)
                }
            case .supplemental:
                supplementalSources.insert(bucket.sourceId)
            case .unresolved:
                unresolvedSources.insert(bucket.sourceId)
            }
        }

        let todayString = dayFormatter.string(from: now)
        var heatmap: [HeatmapDay] = []
        var trend: [UsageTrendPoint] = []
        for day in dayStrings {
            let valued = valuedSourcesByDay[day] ?? []
            if valued.isEmpty {
                // Unknown for the metric across all contributing sources:
                // unavailable, null, no contributing sources. Distinct from a
                // measured zero; never implies absence and never breaks a
                // streak. (The contract's null/coverage pairing requires
                // unavailable coverage for null values.)
                heatmap.append(HeatmapDay(day: day, value: nil, coverage: .unavailable, sourceIds: []))
                trend.append(UsageTrendPoint(day: day, value: nil, coverage: .unavailable, sourceIds: []))
            } else {
                let coverages = coverageByDay[day] ?? []
                var coverage: InsightsCoverage = .complete
                if coverages.contains(.partial) || coverages.contains(.unavailable) {
                    coverage = .partial
                }
                // A source was observed that day but reported no value for
                // this metric: the day's total is a partial view.
                if !(presentWithoutValueByDay[day] ?? []).isEmpty {
                    coverage = .partial
                }
                if currentDayPartial, day == todayString, coverage == .complete {
                    coverage = .partial
                }
                let value = valueByDay[day] ?? 0
                heatmap.append(HeatmapDay(day: day, value: value, coverage: coverage, sourceIds: valued.sorted()))
                trend.append(UsageTrendPoint(day: day, value: value, coverage: coverage, sourceIds: valued.sorted()))
            }
        }
        return AggregatedDays(
            heatmap: heatmap,
            trend: trend,
            unresolvedSourceIds: unresolvedSources,
            supplementalSourceIds: supplementalSources
        )
    }

    /// Summary cards for the period, computed from the same merged days the
    /// heatmap uses so cards/heatmap/trend agree by construction.
    ///
    /// An entirely unknown period (no day has contributing data) yields
    /// null/unavailable measures — missing data is never rendered as zero.
    /// - Parameter now: injected clock driving the "today" determination in
    ///   the query's reporting timezone.
    static func buildCards(
        days: AggregatedDays,
        query: InsightsQuery,
        sources: [SourceRegistration],
        now: Date
    ) -> [InsightsCard] {
        let primarySourceIds = sources
            .filter { $0.overlapPolicy == .primary }
            .map(\.sourceId)
            .filter { query.sourceIds.isEmpty || query.sourceIds.contains($0) }

        let heatmapDays = days.heatmap
        let todayString = todayDayString(query: query, now: now)
        let allUnknown = heatmapDays.allSatisfy { $0.coverage == .unavailable }
        let periodKnown = !allUnknown
        let periodValue: Double? = periodKnown ? heatmapDays.compactMap(\.value).reduce(0, +) : nil
        let activeDays: Double? = periodKnown
            ? Double(heatmapDays.filter { ($0.value ?? 0) > 0 }.count)
            : nil

        let todayDay = heatmapDays.first { $0.day == todayString }
        let todayValue: Double? = todayDay?.value

        var cards: [InsightsCard] = []
        cards.append(InsightsCard(
            id: "today_" + query.metric.rawValue,
            title: "Today's " + query.metric.rawValue,
            measure: InsightsMeasure(
                value: todayValue,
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
                coverage: periodKnown
                    ? (heatmapDays.allSatisfy { $0.coverage == .complete } ? .complete : .partial)
                    : .unavailable
            ),
            sourceIds: periodKnown ? primarySourceIds : [],
            detail: nil
        ))
        cards.append(InsightsCard(
            id: "activeDays",
            title: "Observed active days",
            measure: InsightsMeasure(
                value: activeDays,
                unit: .days,
                basis: .observed,
                coverage: periodKnown
                    ? (heatmapDays.allSatisfy { $0.coverage != .unavailable } ? .complete : .partial)
                    : .unavailable
            ),
            sourceIds: periodKnown ? primarySourceIds : [],
            detail: "Days with recorded usage; not a productivity score."
        ))
        return cards
    }

    static func metricKeyFor(_ metric: InsightsMetric) -> UsageMetricKey {
        switch metric {
        case .tokens: return .totalTokens
        case .requests: return .requests
        case .turns: return .turns
        case .sessions: return .sessions
        }
    }

    static func contractUnit(for metric: InsightsMetric) -> InsightsUnit {
        switch metric {
        case .tokens: return .tokens
        case .requests: return .requests
        case .turns: return .turns
        case .sessions: return .sessions
        }
    }

    private static func todayDayString(query: InsightsQuery, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: query.timeZone) ?? .current
        let formatter = DateFormatter()
        formatter.locale = calendar.locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }
}
