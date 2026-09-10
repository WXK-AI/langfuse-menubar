import Foundation

/// Demo dataset selectable for previews, QA screenshots, and the
/// `-insights-demo <name>` launch argument.
enum InsightsDemoDataset: String, CaseIterable, Identifiable, Sendable {
    case complete
    case partial
    case disconnected

    var id: String { rawValue }

    var title: String {
        switch self {
        case .complete: return "Complete"
        case .partial: return "Partial history"
        case .disconnected: return "Disconnected"
        }
    }

    var fixtureResource: String {
        switch self {
        case .complete: return "demo.complete"
        case .partial: return "demo.partial"
        case .disconnected: return "demo.disconnected"
        }
    }
}

/// UI-owned demo provider: decodes the contract fixtures and serves them
/// through the same seam GLM's production provider will implement.
///
/// - Every payload keeps `mode: demo`, so the window labels it visibly.
/// - The view model pins its clock to `generatedAt`, keeping quota freshness
///   deterministic in screenshots.
/// - Queries are answered by slicing the loaded fixture: period, metric, and
///   source filtering behave like the production contract without inventing
///   values. Unsupported metrics return null-valued days (never zeroes).
@MainActor
final class DemoInsightsProvider: InsightsProviding {

    private(set) var snapshot: InsightsPreviewSnapshot?
    private(set) var isLoading = false
    private(set) var lastError: InsightsProviderError?

    private let dataset: InsightsDemoDataset
    private var base: InsightsPreviewSnapshot?

    /// The fixture's publication time, decoded eagerly so the view model can
    /// pin its demo clock before computing the initial reporting range.
    let prewarmedGeneratedAt: Date?

    init(dataset: InsightsDemoDataset) {
        self.dataset = dataset
        self.prewarmedGeneratedAt = (try? Self.loadFixture(dataset))?.generatedAt
    }

    func load(query: InsightsPreviewQuery) async {
        isLoading = true
        defer { isLoading = false }
        if base == nil {
            do {
                base = try Self.loadFixture(dataset)
                lastError = nil
            } catch let error as InsightsPreviewError {
                lastError = Self.mapError(error)
                snapshot = nil
                return
            } catch {
                lastError = .decodeFailed(error.localizedDescription)
                snapshot = nil
                return
            }
        }
        guard let base else {
            snapshot = nil
            return
        }
        snapshot = Self.slice(base, query: query)
        lastError = nil
    }

    func refresh() async {
        // Demo refresh re-serves the current fixture; there is no live source
        // to poll and no fabricated "just now" observation.
        guard let base else { return }
        if let snapshot {
            self.snapshot = Self.slice(base, query: snapshot.query)
        }
    }

    private static func mapError(_ error: InsightsPreviewError) -> InsightsProviderError {
        switch error {
        case .fixtureMissing(let name):
            return .fixtureMissing(name)
        case .unsupportedSchemaVersion(let version):
            return .unsupportedSchemaVersion(version)
        }
    }

    // MARK: - Fixture access

    static func loadFixture(_ dataset: InsightsDemoDataset) throws -> InsightsPreviewSnapshot {
        guard let url = Bundle.main.url(forResource: dataset.fixtureResource, withExtension: "json") else {
            throw InsightsPreviewError.fixtureMissing(dataset.fixtureResource)
        }
        let data = try Data(contentsOf: url)
        return try InsightsPreviewSnapshot.decode(data)
    }

    /// Answers `query` from a loaded fixture without fabricating values:
    ///
    /// - Days outside the requested range drop out.
    /// - Deselected sources are removed from each day's contributors; a day
    ///   left with no contributors becomes unknown (null), matching the
    ///   contract's "unknown for all selected sources" rule.
    /// - A metric the selected sources cannot supply yields null-valued days
    ///   with unavailable coverage and unavailable cards.
    static func slice(_ base: InsightsPreviewSnapshot, query: InsightsPreviewQuery) -> InsightsPreviewSnapshot {
        // An empty sourceIds means the UI hasn't restricted the query (the
        // contract's "all sources" case); treat it as the full set.
        let selectedSources = query.sourceIds.isEmpty
            ? base.sources
            : base.sources.filter { query.sourceIds.contains($0.id) }
        let selectedIDs = Set(selectedSources.map(\.id))

        func sliceDay(_ day: InsightsPreviewDay) -> InsightsPreviewDay {
            let contributors = day.sourceIds.filter { selectedIDs.contains($0) }
            if day.value == nil || contributors.isEmpty {
                return InsightsPreviewDay(day: day.day, value: nil, coverage: .unavailable, sourceIds: contributors)
            }
            return InsightsPreviewDay(day: day.day, value: day.value, coverage: day.coverage, sourceIds: contributors)
        }

        let metricSupported = selectedSources.contains { source in
            switch query.metric {
            case "tokens": return source.capabilities.contains(.tokenHistory)
            case "requests": return source.capabilities.contains(.requestHistory)
            case "turns": return source.capabilities.contains(.turnHistory)
            case "sessions": return source.capabilities.contains(.sessionHistory)
            default: return false
            }
        }

        let inRange = base.heatmap.days.filter { $0.day >= query.startDay && $0.day <= query.endDay }
        let slicedDays: [InsightsPreviewDay]
        if metricSupported {
            slicedDays = inRange.map(sliceDay)
        } else {
            slicedDays = inRange.map {
                InsightsPreviewDay(day: $0.day, value: nil, coverage: .unavailable, sourceIds: [])
            }
        }

        let unit = InsightsPreviewUnit(rawValue: query.metric) ?? base.heatmap.unit

        let cards = base.cards.map { card -> InsightsPreviewCard in
            var measure = card.measure
            var sourceIds = card.sourceIds.filter { selectedIDs.contains($0) }
            if card.id == "periodTokens" {
                // Re-sum only over days still known for the selection.
                let known = slicedDays.compactMap(\.value)
                if known.isEmpty {
                    measure = InsightsPreviewMeasure(value: nil, unit: unit, basis: .unavailable, coverage: .unavailable)
                } else {
                    let total = known.reduce(0, +)
                    let coverage: InsightsPreviewCoverage = slicedDays.contains { $0.coverage != .complete } ? .partial : .complete
                    measure = InsightsPreviewMeasure(value: total, unit: unit, basis: card.measure.basis == .unavailable ? .reported : card.measure.basis, coverage: coverage)
                }
                sourceIds = Array(Set(slicedDays.flatMap(\.sourceIds)))
            } else if card.id == "activeDays" {
                let active = slicedDays.filter { ($0.value ?? 0) > 0 }.count
                let anyKnown = slicedDays.contains { $0.value != nil }
                let coverage: InsightsPreviewCoverage = slicedDays.contains { $0.coverage != .complete } ? .partial : .complete
                measure = InsightsPreviewMeasure(
                    value: anyKnown ? Double(active) : nil,
                    unit: .days,
                    basis: anyKnown ? .observed : .unavailable,
                    coverage: anyKnown ? coverage : .unavailable
                )
                sourceIds = Array(Set(slicedDays.flatMap(\.sourceIds)))
            } else if card.id == "todayTokens" {
                let today = slicedDays.last(where: { $0.day == query.endDay }) ?? slicedDays.last
                if let today, let value = today.value {
                    measure = InsightsPreviewMeasure(value: value, unit: unit, basis: .reported, coverage: today.coverage)
                } else {
                    measure = InsightsPreviewMeasure(value: nil, unit: unit, basis: .unavailable, coverage: .unavailable)
                }
                sourceIds = today?.sourceIds ?? []
            } else if sourceIds.isEmpty && card.measure.coverage != .unavailable {
                measure = InsightsPreviewMeasure(value: nil, unit: card.measure.unit, basis: .unavailable, coverage: .unavailable)
            }
            return InsightsPreviewCard(id: card.id, title: card.title, measure: measure, sourceIds: sourceIds, detail: card.detail)
        }

        let breakdowns = base.breakdowns.map { breakdown -> InsightsPreviewBreakdown in
            let rows = breakdown.rows
                .map { row -> InsightsPreviewBreakdownRow in
                    let ids = row.sourceIds.filter { selectedIDs.contains($0) }
                    return InsightsPreviewBreakdownRow(
                        id: row.id,
                        name: row.name,
                        value: ids.isEmpty ? nil : row.value,
                        sourceIds: ids
                    )
                }
                .filter { $0.value != nil || !rowKeepsNoSources($0) }
            let coverage: InsightsPreviewCoverage
            if breakdown.coverage == .unavailable || !metricSupported {
                coverage = .unavailable
            } else {
                coverage = breakdown.coverage
            }
            return InsightsPreviewBreakdown(
                id: breakdown.id,
                title: breakdown.title,
                metric: query.metric,
                unit: unit,
                coverage: coverage,
                rows: metricSupported ? rows : []
            )
        }

        let quotaAccounts = base.quotaAccounts.filter { selectedIDs.contains($0.sourceId) }

        return InsightsPreviewSnapshot(
            schemaVersion: base.schemaVersion,
            mode: base.mode,
            generatedAt: base.generatedAt,
            query: query,
            sources: selectedSources,
            cards: cards,
            heatmap: InsightsPreviewHeatmap(metric: query.metric, unit: unit, timeZone: query.timeZone, days: slicedDays),
            trend: InsightsPreviewTrend(metric: query.metric, unit: unit, days: slicedDays),
            breakdowns: breakdowns,
            quotaAccounts: quotaAccounts,
            insights: base.insights.filter { insight in
                insight.sourceIds.contains { selectedIDs.contains($0) }
            }
        )
    }

    private static func rowKeepsNoSources(_ row: InsightsPreviewBreakdownRow) -> Bool {
        row.sourceIds.isEmpty
    }
}
