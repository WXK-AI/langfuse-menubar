import Foundation
import SwiftUI

/// Reporting periods offered by the window. The backend receives explicit
/// inclusive day ranges — never a vague "all time" for data collected only
/// since installation.
enum InsightsPeriod: String, CaseIterable, Identifiable, Sendable {
    case threeMonths = "3M"
    case sixMonths = "6M"
    case twelveMonths = "12M"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .threeMonths: return "3 months"
        case .sixMonths: return "6 months"
        case .twelveMonths: return "12 months"
        }
    }

    var approximateDays: Int {
        switch self {
        case .threeMonths: return 92
        case .sixMonths: return 183
        case .twelveMonths: return 365
        }
    }
}

/// Usage metric. Availability is source-driven: a metric is only selectable
/// when at least one selected source reports the matching capability.
enum InsightsMetric: String, CaseIterable, Identifiable, Sendable {
    case tokens, requests, turns, sessions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tokens: return "Tokens"
        case .requests: return "Requests"
        case .turns: return "Turns"
        case .sessions: return "Sessions"
        }
    }

    /// Capability a source must report for this metric to be selectable.
    var requiredCapability: InsightsPreviewCapability {
        switch self {
        case .tokens: return .tokenHistory
        case .requests: return .requestHistory
        case .turns: return .turnHistory
        case .sessions: return .sessionHistory
        }
    }

    var unit: InsightsPreviewUnit {
        switch self {
        case .tokens: return .tokens
        case .requests: return .requests
        case .turns: return .turns
        case .sessions: return .sessions
        }
    }
}

/// Sidebar destinations. Projects/models live inside Usage as breakdowns
/// until enough functionality justifies separate pages.
enum InsightsPage: String, CaseIterable, Identifiable, Sendable {
    case overview = "Overview"
    case usage = "Usage"
    case accounts = "Accounts & Limits"
    case connections = "Connections"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .usage: return "chart.bar.xaxis"
        case .accounts: return "gauge.with.dots.needle.67percent"
        case .connections: return "point.3.connected.trianglepath.dotted"
        }
    }
}

/// Which quota values the card header emphasizes.
enum QuotaSort: String, CaseIterable, Identifiable, Sendable {
    case closestToLimit = "Closest to limit"
    case byProvider = "Provider"

    var id: String { rawValue }
}

/// Presentation state + interaction for the whole Insights window. Views stay
/// dumb: formatting lives in `InsightsFormatting`, derived state lives here,
/// and all data arrives through `InsightsProviding`.
@MainActor
final class InsightsViewModel: ObservableObject {

    // MARK: - Query state

    @Published var period: InsightsPeriod = .sixMonths {
        didSet { scheduleQueryReload() }
    }
    @Published var metric: InsightsMetric = .tokens {
        didSet { scheduleQueryReload() }
    }
    /// Selected source IDs. Nil means "all sources the backend knows about".
    @Published var selectedSourceIDs: Set<String>? {
        didSet { scheduleQueryReload() }
    }

    // MARK: - Interaction state

    @Published var selectedPage: InsightsPage = .overview
    /// Selected heatmap day (contract day string in the reporting time zone).
    @Published var selectedDay: String? {
        didSet { updateSelectionCoverageNotice() }
    }
    @Published var hoveredDay: String?
    @Published var quotaSort: QuotaSort = .closestToLimit

    // MARK: - Published snapshot state

    @Published private(set) var snapshot: InsightsPreviewSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?

    let provider: InsightsProviding

    /// Clock used for freshness/reset/future-day logic and the reporting-day
    /// range. Demo mode pins this to the fixture's `generatedAt` so quota
    /// states and the visible period stay stable in screenshots.
    private var clock: any AppClock

    /// Calendar used for the reporting window. The contract carries an IANA
    /// zone per query; the range is computed against this zone and re-issued
    /// when the loaded snapshot reports a different one.
    private(set) var reportingTimeZone: TimeZone

    private var queryRevision = 0

    init(provider: InsightsProviding, clock: any AppClock = SystemClock(), timeZone: TimeZone = .current) {
        self.provider = provider
        self.clock = clock
        self.reportingTimeZone = timeZone
        // Demo providers pin their clock up-front so the initial query range
        // is computed against the fixture's reporting day, not wall time.
        if let demo = provider as? DemoInsightsProvider, let generatedAt = demo.prewarmedGeneratedAt {
            self.clock = FixedInsightsClock(fixed: generatedAt)
        }
    }

    var now: Date { clock.now() }

    // MARK: - Derived source state

    var sources: [InsightsPreviewSource] {
        snapshot?.sources ?? []
    }

    /// Sources a filter chip can select. Unknown extra IDs in a query simply
    /// don't appear here.
    var selectableSources: [InsightsPreviewSource] {
        sources
    }

    var isSourceSelected: (InsightsPreviewSource) -> Bool {
        { [selectedSourceIDs] source in
            guard let selectedSourceIDs else { return true }
            return selectedSourceIDs.contains(source.id)
        }
    }

    func toggleSource(_ source: InsightsPreviewSource) {
        var ids = selectedSourceIDs ?? Set(sources.map(\.id))
        if ids.contains(source.id) {
            ids.remove(source.id)
        } else {
            ids.insert(source.id)
        }
        selectedSourceIDs = ids
    }

    func selectAllSources() {
        selectedSourceIDs = nil
    }

    var allSourcesSelected: Bool { selectedSourceIDs == nil }

    /// Metrics any selected source can supply; unsupported metrics are hidden
    /// rather than rendered as zero.
    var availableMetrics: [InsightsMetric] {
        let active = sources.filter(isSourceSelected)
        let capabilities = Set(active.flatMap(\.capabilities))
        return InsightsMetric.allCases.filter { capabilities.contains($0.requiredCapability) }
    }

    // MARK: - Query construction

    /// Inclusive day range for the current period, in the reporting calendar.
    func dayRange(for period: InsightsPeriod, now: Date? = nil) -> (start: String, end: String) {
        let calendar = InsightsFormatting.gregorian(timeZone: reportingTimeZone)
        let reference = now ?? self.now
        let endDay = InsightsFormatting.dayString(for: reference, timeZone: reportingTimeZone)
        guard
            let endDate = InsightsFormatting.date(forDay: endDay, timeZone: reportingTimeZone),
            let startDate = calendar.date(byAdding: .day, value: -(period.approximateDays - 1), to: endDate)
        else {
            return (endDay, endDay)
        }
        return (InsightsFormatting.dayString(for: startDate, timeZone: reportingTimeZone), endDay)
    }

    func currentQuery() -> InsightsPreviewQuery {
        let range = dayRange(for: period)
        let ids: [String]
        if let selectedSourceIDs {
            ids = sources.map(\.id).filter { selectedSourceIDs.contains($0) }
        } else {
            ids = sources.map(\.id)
        }
        return InsightsPreviewQuery(
            startDay: range.start,
            endDay: range.end,
            timeZone: reportingTimeZone.identifier,
            sourceIds: ids,
            metric: metric.rawValue
        )
    }

    // MARK: - Loading

    func loadInitial() async {
        await reloadQuery()
    }

    private func scheduleQueryReload() {
        // Metric availability can shrink when sources change; clamp first.
        if !availableMetrics.contains(metric), let fallback = availableMetrics.first {
            metric = fallback
            return // the metric didSet will schedule the reload
        }
        if let selectedDay, let days = snapshot?.heatmap.days.map(\.day), !days.contains(selectedDay) {
            self.selectedDay = nil
        }
        queryRevision += 1
        let revision = queryRevision
        let query = currentQuery()
        Task { [weak self] in
            await self?.runLoad(query: query, revision: revision)
        }
    }

    private func reloadQuery() async {
        queryRevision += 1
        let revision = queryRevision
        await runLoad(query: currentQuery(), revision: revision)
    }

    private func runLoad(query: InsightsPreviewQuery, revision: Int) async {
        guard revision == queryRevision else { return }
        isLoading = true
        loadError = nil
        await provider.load(query: query)
        guard revision == queryRevision else { return }
        snapshot = provider.snapshot
        isLoading = provider.isLoading
        pinDemoClockIfNeeded()
        clampSelectionToLoadedDays()
        requeryIfTimeZoneDrifted(from: query)
    }

    /// Reporting days must be computed in the snapshot's zone; when the
    /// provider answers from a different zone (e.g. the fixtures' reporting
    /// calendar), adopt it and re-issue the range once.
    private func requeryIfTimeZoneDrifted(from query: InsightsPreviewQuery) {
        guard let snapshot,
              snapshot.query.timeZone != query.timeZone,
              let zone = TimeZone(identifier: snapshot.query.timeZone) else { return }
        reportingTimeZone = zone
        queryRevision += 1
        let revision = queryRevision
        let corrected = currentQuery()
        guard corrected.startDay != snapshot.query.startDay || corrected.endDay != snapshot.query.endDay else {
            return
        }
        Task { [weak self] in
            await self?.runLoad(query: corrected, revision: revision)
        }
    }

    func refresh() {
        queryRevision += 1
        let revision = queryRevision
        Task { [weak self] in
            guard let self else { return }
            isLoading = true
            await provider.refresh()
            guard revision == queryRevision else { return }
            snapshot = provider.snapshot
            isLoading = provider.isLoading
            pinDemoClockIfNeeded()
        }
    }

    /// Demo fixtures are fixed in time; pinning the clock to `generatedAt`
    /// keeps freshness, reset countdowns, and future-day disabling stable.
    private func pinDemoClockIfNeeded() {
        guard let snapshot, snapshot.mode == .demo else { return }
        clock = FixedInsightsClock(fixed: snapshot.generatedAt)
    }

    private func clampSelectionToLoadedDays() {
        guard let selectedDay else { return }
        guard let days = snapshot?.heatmap.days.map(\.day), days.contains(selectedDay) else {
            self.selectedDay = nil
            return
        }
    }

    // MARK: - Demo labeling

    var isDemo: Bool { snapshot?.mode == .demo }

    // MARK: - Cards

    func card(id: String) -> InsightsPreviewCard? {
        snapshot?.cards.first { $0.id == id }
    }

    var summaryCards: [InsightsPreviewCard] {
        snapshot?.cards ?? []
    }

    // MARK: - Heatmap

    var heatmapDays: [InsightsPreviewDay] {
        snapshot?.heatmap.days ?? []
    }

    var heatmapUnit: InsightsPreviewUnit {
        snapshot?.heatmap.unit ?? metric.unit
    }

    /// Maximum measured value across the heatmap; drives a stable intensity
    /// scale for the whole comparison (not re-normalized per week).
    var heatmapScaleMax: Double {
        let values = heatmapDays.compactMap(\.value)
        return values.max() ?? 0
    }

    func heatmapDay(id: String) -> InsightsPreviewDay? {
        heatmapDays.first { $0.day == id }
    }

    /// Future dates (after the clock's reporting day) are disabled, not zero.
    func isFutureDay(_ day: String) -> Bool {
        day > InsightsFormatting.dayString(for: now, timeZone: reportingTimeZone)
    }

    func selectDay(_ day: String) {
        guard !isFutureDay(day) else { return }
        selectedDay = day
    }

    func clearDaySelection() {
        selectedDay = nil
    }

    /// Keyboard navigation moves within loaded, non-future days.
    func moveDaySelection(from day: String, byDays delta: Int) -> String? {
        let days = heatmapDays.map(\.day)
        guard let index = days.firstIndex(of: day) else { return nil }
        var candidate = index + delta
        while candidate >= 0 && candidate < days.count {
            if !isFutureDay(days[candidate]) { return days[candidate] }
            candidate += delta > 0 ? 1 : -1
        }
        return nil
    }

    // MARK: - Selected-day context

    /// Trend days for the chart: the full period, or a window centered on the
    /// selected day so selection updates trend context.
    var visibleTrendDays: [InsightsPreviewDay] {
        let days = snapshot?.trend.days ?? []
        guard let selectedDay,
              let index = days.firstIndex(where: { $0.day == selectedDay }) else {
            return days
        }
        let lower = max(0, index - 14)
        let upper = min(days.count, index + 15)
        return Array(days[lower..<upper])
    }

    var selectedDaySummary: (day: InsightsPreviewDay, fullDate: String)? {
        guard let selectedDay, let day = heatmapDay(id: selectedDay) else { return nil }
        return (day, InsightsFormatting.fullDay(selectedDay, timeZone: reportingTimeZone))
    }

    /// Names of sources contributing to a day, for the detail panel.
    func contributorNames(for day: InsightsPreviewDay) -> [String] {
        day.sourceIds.map { id in
            sources.first { $0.id == id }?.displayName ?? id
        }
    }

    // MARK: - Coverage / overlap notice

    /// Coverage explanation for the current view: partial days, unknown days,
    /// and unresolved overlap between sources.
    private(set) var selectionCoverageNotice: String?

    var coverageNotice: String? {
        if let selectionCoverageNotice { return selectionCoverageNotice }
        guard let snapshot else { return nil }
        var parts: [String] = []
        let days = snapshot.heatmap.days
        let unknown = days.filter { $0.coverage == .unavailable }.count
        let partial = days.filter { $0.coverage == .partial }.count
        if unknown > 0 {
            parts.append("\(unknown) day\(unknown == 1 ? "" : "s") in this period have no recorded history — unknown is not zero.")
        }
        if partial > 0 {
            parts.append("\(partial) day\(partial == 1 ? "" : "s") include only part of the selected sources.")
        }
        let unresolved = snapshot.sources.filter { $0.overlapPolicy == .unresolved }
        if !unresolved.isEmpty {
            let names = unresolved.map(\.displayName).joined(separator: ", ")
            parts.append("Overlap between \(names) is unresolved; their values enrich detail without raising the total.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func updateSelectionCoverageNotice() {
        guard let selectedDay, let day = heatmapDay(id: selectedDay) else {
            selectionCoverageNotice = nil
            return
        }
        switch day.coverage {
        case .complete:
            selectionCoverageNotice = nil
        case .partial:
            selectionCoverageNotice = "This day includes only part of the selected sources; missing sources are not counted as inactive."
        case .unavailable:
            selectionCoverageNotice = "No history is recorded for this day from the selected sources. Unknown is not zero."
        }
    }

    // MARK: - Breakdowns

    var breakdowns: [InsightsPreviewBreakdown] {
        snapshot?.breakdowns ?? []
    }

    /// Total used for share fractions: sum of known rows only. Breakdowns are
    /// attribution of the same usage — never added to the headline totals.
    func breakdownShareTotal(_ breakdown: InsightsPreviewBreakdown) -> Double {
        breakdown.rows.compactMap(\.value).reduce(0, +)
    }

    // MARK: - Quota accounts

    var quotaAccounts: [InsightsPreviewQuotaAccount] {
        let accounts = snapshot?.quotaAccounts ?? []
        switch quotaSort {
        case .byProvider:
            return accounts.sorted { ($0.providerId, $0.displayName) < ($1.providerId, $1.displayName) }
        case .closestToLimit:
            return accounts.sorted { lhs, rhs in
                maxUsed(lhs) > maxUsed(rhs)
            }
        }
    }

    /// Highest used percentage across an account's windows (nil when unknown).
    func maxUsed(_ account: InsightsPreviewQuotaAccount) -> Double {
        account.windows.compactMap(\.usedPercent).max() ?? -1
    }

    /// Effective display state for an account: a snapshot past `staleAfter`
    /// renders stale even if it arrived as available, and a reset time that has
    /// passed without a new observation means "awaiting confirmation", never
    /// an assumed refill.
    func effectiveQuotaState(_ account: InsightsPreviewQuotaAccount) -> InsightsPreviewQuotaState {
        switch account.state {
        case .available:
            if let staleAfter = account.staleAfter, now > staleAfter {
                return .stale
            }
            return .available
        default:
            return account.state
        }
    }

    /// True when any window's reset elapsed while the observation is stale.
    func hasUnconfirmedReset(_ account: InsightsPreviewQuotaAccount) -> Bool {
        guard effectiveQuotaState(account) == .stale else { return false }
        return account.windows.contains { window in
            guard let resetAt = window.resetAt else { return false }
            return resetAt <= now
        }
    }

    // MARK: - Insights observations

    var insights: [InsightsPreviewInsight] {
        snapshot?.insights ?? []
    }

    // MARK: - Last-update text

    var lastUpdateText: String {
        guard let snapshot else { return "Not loaded" }
        let successes = snapshot.sources.compactMap(\.lastSuccessAt)
        guard let latest = successes.max() else { return "No successful update yet" }
        return InsightsFormatting.freshnessText(observedAt: latest, now: now) ?? "No successful update yet"
    }
}

/// Clock pinned to one instant (demo fixtures).
struct FixedInsightsClock: AppClock {
    let fixed: Date
    func now() -> Date { fixed }
}
