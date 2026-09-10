import Foundation

/// Production-safe placeholder used until GLM's real provider is wired in.
/// Publishes a minimal live (never demo) snapshot with no sources, no
/// history, and no quota — an honest disconnected state. A normal app launch
/// must never fall back to demo fixtures.
@MainActor
final class DisconnectedInsightsProvider: InsightsProviding {

    private(set) var snapshot: InsightsPreviewSnapshot?
    private(set) var isLoading = false
    private(set) var lastError: InsightsProviderError?

    func load(query: InsightsPreviewQuery) async {
        isLoading = true
        defer { isLoading = false }
        snapshot = Self.emptySnapshot(query: query)
        lastError = nil
    }

    func refresh() async {
        guard let snapshot else { return }
        self.snapshot = Self.emptySnapshot(query: snapshot.query)
    }

    /// An empty live snapshot: every value null/unavailable, no sources, no
    /// days. The UI renders its designed disconnected/empty states from this.
    private static func emptySnapshot(query: InsightsPreviewQuery) -> InsightsPreviewSnapshot {
        let days = dayStrings(start: query.startDay, end: query.endDay, timeZone: query.timeZone)
        let heatmapDays = days.map {
            InsightsPreviewDay(day: $0, value: nil, coverage: .unavailable, sourceIds: [])
        }
        return InsightsPreviewSnapshot(
            schemaVersion: 1,
            mode: .live,
            generatedAt: Date(),
            query: query,
            sources: [],
            cards: Self.unavailableCards(),
            heatmap: InsightsPreviewHeatmap(metric: query.metric, unit: InsightsPreviewUnit(rawValue: query.metric) ?? .tokens, timeZone: query.timeZone, days: heatmapDays),
            trend: InsightsPreviewTrend(metric: query.metric, unit: InsightsPreviewUnit(rawValue: query.metric) ?? .tokens, days: heatmapDays),
            breakdowns: [],
            quotaAccounts: [],
            insights: []
        )
    }

    private static func unavailableCards() -> [InsightsPreviewCard] {
        let specs: [(String, String, InsightsPreviewUnit)] = [
            ("todayTokens", "Today’s tokens", .tokens),
            ("periodTokens", "Tokens in selected period", .tokens),
            ("activeDays", "Observed active days", .days),
            ("apiEquivalent", "API-equivalent estimate", .USD)
        ]
        return specs.map { id, title, unit in
            InsightsPreviewCard(
                id: id,
                title: title,
                measure: InsightsPreviewMeasure(value: nil, unit: unit, basis: .unavailable, coverage: .unavailable),
                sourceIds: [],
                detail: "Connect a source to view this measure."
            )
        }
    }

    private static func dayStrings(start: String, end: String, timeZone: String) -> [String] {
        let zone = TimeZone(identifier: timeZone) ?? .current
        guard
            let startDate = InsightsFormatting.date(forDay: start, timeZone: zone),
            let endDate = InsightsFormatting.date(forDay: end, timeZone: zone),
            startDate <= endDate
        else { return [start] }
        var result: [String] = []
        let calendar = InsightsFormatting.gregorian(timeZone: zone)
        var cursor = startDate
        // Cap defensively so a malformed range can't loop unboundedly.
        let maxDays = 400
        while cursor <= endDate && result.count < maxDays {
            result.append(InsightsFormatting.dayString(for: cursor, timeZone: zone))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }
}
