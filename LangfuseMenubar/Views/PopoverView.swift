import SwiftUI
import AppKit

/// Menu-bar panel in the CodexBar mold: a flat, sectioned column — hero cost
/// with a labeled budget bar, seven-day chart, a grouped metrics list, top
/// models with share fills, and a demoted metadata + toolbar footer.
///
/// Status lives in one tinted capsule in the header; transient conditions
/// (stale data, offline, rate limiting, degraded compatibility, hard errors)
/// render as tinted notice rows.
struct PopoverView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    /// Shared Insights view model, injected at the scene root so the popover
    /// heatmap and the full window stay in sync.
    @EnvironmentObject private var insightsViewModel: InsightsViewModel

    /// Day currently hovered in the seven-day chart (drives the chart readout).
    @State private var hoveredDay: Date?

    private static let popoverWidth: CGFloat = 320
    private static let chartHeight: CGFloat = 42

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            noticeStack
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    todaySection
                    Divider()
                    metricsCard
                    topModelsCard
                    insightsSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: Self.detailsMaxHeight)
            footer
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(width: Self.popoverWidth)
        .onAppear {
            if !model.hasCompletedOnboarding {
                showSettings()
            }
        }
    }

    /// Compact Insights heatmap + readout, shown on a single click of the
    /// menu-bar icon. Rendered only when the shared view model is present.
    @ViewBuilder
    private var insightsSection: some View {
        PopoverInsightsSection(viewModel: insightsViewModel, onOpenInsights: showInsights)
            .task {
                if insightsViewModel.snapshot == nil {
                    await insightsViewModel.loadInitial()
                }
            }
    }

    /// Cap the variable-height details area to the visible screen so the header,
    /// cost summary, and footer actions always stay reachable.
    private static var detailsMaxHeight: CGFloat {
        let visible = NSScreen.main?.visibleFrame.height ?? 800
        return max(280, visible - 260)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 13, height: 13)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(model.connection.displayName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            StatusChip(status: model.status)
        }
    }

    // MARK: - Notices

    /// Tinted, icon-led rows replacing the old stack of plain caption lines.
    @ViewBuilder
    private var noticeStack: some View {
        let items = notices
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { notice in
                    NoticeRow(notice: notice) { action in
                        handleNoticeAction(action)
                    }
                }
            }
        }
    }

    private func handleNoticeAction(_ action: PopoverNotice.Action) {
        switch action {
        case .openSettings:
            showSettings()
        case .retryNow:
            model.refresh()
        }
    }

    private var notices: [PopoverNotice] {
        var result: [PopoverNotice] = []

        // Hard error text stays suppressed while stale data is still on screen,
        // matching the previous behaviour (the capsule keeps signalling it, and
        // its tooltip / accessibility label carry the full message).
        if case .error(let message) = model.status,
           !model.isStale || model.snapshot.refreshedAt == .distantPast {
            let auth = message.contains("Authentication failed") || message.contains("public and secret keys")
            result.append(
                PopoverNotice(
                    icon: "exclamationmark.octagon.fill",
                    text: message,
                    role: .critical,
                    action: auth ? .openSettings : nil,
                    actionTitle: auth ? "Fix credentials" : nil
                )
            )
        }

        if model.hasAnyThresholdWarning {
            result.append(
                PopoverNotice(
                    icon: "exclamationmark.triangle.fill",
                    text: "Above threshold: " + breachedThresholdNames.joined(separator: ", "),
                    role: .caution
                )
            )
        }

        if model.isStale {
            result.append(
                PopoverNotice(
                    icon: "clock.arrow.circlepath",
                    text: "Showing last successful data (stale)",
                    role: .caution
                )
            )
        }

        if case .offline = model.status {
            result.append(
                PopoverNotice(
                    icon: ConnectionStatus.offline.systemImage,
                    text: ConnectionStatus.offline.label,
                    role: .info
                )
            )
        }

        if let until = model.rateLimitedUntil, until > Date() {
            result.append(
                PopoverNotice(
                    icon: "hourglass",
                    text: "Rate limited — retry at \(Formatters.formatAbsoluteTime(until))",
                    role: .caution,
                    action: .retryNow,
                    actionTitle: "Retry now"
                )
            )
        } else if let caption = model.rateLimitCaption {
            result.append(PopoverNotice(icon: "hourglass", text: caption, role: .caution))
        }

        if let caption = model.compatibilityDegradedCaption {
            result.append(PopoverNotice(icon: "info.circle", text: caption, role: .info))
        }

        return result
    }

    private var breachedThresholdNames: [String] {
        let warnings = model.thresholdWarnings
        var names: [String] = []
        if warnings.costBreached { names.append("Cost") }
        if warnings.p95Breached { names.append("P95 latency") }
        if warnings.errorRateBreached { names.append("Error rate") }
        return names
    }

    // MARK: - Today (hero + budget bar + seven-day history)

    private var todaySection: some View {
        let warnings = model.thresholdWarnings
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Today's cost")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.costDisplay)
                        .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(warnings.costBreached ? Color.orange : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    if model.isTodayEmpty {
                        Text("No usage yet today")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if let delta = deltaVsYesterday {
                        HStack(spacing: 3) {
                            Image(systemName: delta.symbol)
                                .font(.system(size: 9, weight: .bold))
                            Text(delta.text)
                                .font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heroAccessibilityLabel(breached: warnings.costBreached))

            if let fraction = budgetFraction {
                BudgetBar(
                    fraction: fraction,
                    breached: warnings.costBreached,
                    limitText: budgetLimitText,
                    remainingText: budgetRemainingText
                )
            }

            if !model.snapshot.metrics.sparkline.isEmpty {
                sparklineSection
            }
        }
    }

    private func heroAccessibilityLabel(breached: Bool) -> String {
        var label = "Today's cost: \(model.costDisplay)"
        if breached {
            label += ", above threshold"
        }
        if let delta = deltaVsYesterday {
            label += ", \(delta.text)"
        }
        return label
    }

    /// Fraction of the configured daily cost threshold used so far
    /// (`nil` when no threshold is set or nothing has been fetched yet).
    private var budgetFraction: Double? {
        guard model.snapshot.refreshedAt != .distantPast else { return nil }
        guard let limit = model.dailyCostWarning, limit > 0 else { return nil }
        guard let cost = model.resolvedTodayCost, cost.isFinite else { return nil }
        return cost / limit
    }

    private var budgetLimitText: String {
        Formatters.formatCost(model.dailyCostWarning, style: model.currencyDisplayStyle)
    }

    /// "$12.40 left" until the daily limit, or nil once it is spent.
    private var budgetRemainingText: String? {
        guard let limit = model.dailyCostWarning, limit > 0,
              let cost = model.resolvedTodayCost, cost.isFinite, cost < limit else { return nil }
        let remaining = Formatters.formatCost(limit - cost, style: model.currencyDisplayStyle)
        return "\(remaining) left"
    }

    /// Day-over-day change derived from the seven-day history. Days are matched
    /// by calendar date, not array position: the sparkline is only "oldest
    /// first when available" and may omit days.
    private var deltaVsYesterday: (symbol: String, text: String)? {
        guard model.snapshot.refreshedAt != .distantPast else { return nil }
        let points = model.snapshot.metrics.sparkline
        let calendar = Calendar.current
        guard let previous = points.last(where: { calendar.isDateInYesterday($0.day) })?.cost,
              previous > 0 else { return nil }
        let chartToday = points.last(where: { calendar.isDateInToday($0.day) })?.cost
        guard let today = model.snapshot.todayCost ?? chartToday, today.isFinite else { return nil }

        let change: Double = (today - previous) / previous
        let percent: Double = abs(change) * 100
        if percent < 0.5 {
            return ("arrow.right", "flat vs yesterday's full day")
        }
        let rounded: String = percent >= 999 ? "999+" : String(format: "%.0f", percent)
        let symbol: String = change >= 0 ? "arrow.up.right" : "arrow.down.right"
        return (symbol, "\(rounded)% vs yesterday's full day")
    }

    // MARK: - Seven-day chart

    private var sparklineSection: some View {
        let points: [DailyCostPoint] = model.snapshot.metrics.sparkline
        let known: [Double] = points.compactMap { $0.cost }
        let barMax: Double = known.max() ?? 0
        let scale: Double = Self.chartScale(barMax: barMax, threshold: model.dailyCostWarning)
        let thresholdOffset: CGFloat? = Self.thresholdOffset(
            barMax: barMax,
            scale: scale,
            threshold: model.dailyCostWarning
        )

        let total: Double = known.reduce(0, +)
        let hasUnknownDays = points.contains { $0.cost == nil }
        let totalText: String
        if known.isEmpty {
            totalText = "—"
        } else {
            let formatted = Formatters.formatCost(total, style: model.currencyDisplayStyle)
            totalText = hasUnknownDays ? "\(formatted) (partial)" : formatted
        }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Last 7 days")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if thresholdOffset != nil, hoveredDay == nil {
                    HStack(spacing: 3) {
                        Rectangle()
                            .fill(Color.orange.opacity(0.6))
                            .frame(width: 10, height: 1)
                        Text("limit \(budgetLimitText)")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .accessibilityHidden(true)
                }

                Spacer(minLength: 8)
                Text(chartReadout(points: points, totalText: totalText))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(hoveredDay == nil ? Color.secondary : Color.primary)
                    .lineLimit(1)
            }

            ZStack(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(points) { point in
                        barCell(point: point, scale: scale)
                    }
                }
                if let offset = thresholdOffset {
                    Rectangle()
                        .fill(Color.orange.opacity(0.45))
                        .frame(height: 1)
                        .offset(y: -offset)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: Self.chartHeight)

            HStack(spacing: 4) {
                ForEach(points) { point in
                    Text(Self.veryShortWeekday(point.day))
                        .font(.system(size: 9))
                        .foregroundStyle(dayLabelColor(for: point))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sparklineAccessibilityLabel(points: points))
    }

    private func barCell(point: DailyCostPoint, scale: Double) -> some View {
        let cost: Double = point.cost ?? 0
        let isToday: Bool = Calendar.current.isDateInToday(point.day)
        let isHovered: Bool = hoveredDay == point.day
        let barHeight: CGFloat = Self.barHeight(cost: cost, scale: scale)
        let fill: Color = Self.barColor(
            cost: cost,
            threshold: model.dailyCostWarning,
            isToday: isToday,
            isHovered: isHovered
        )
        let dim: Bool = !isHovered && hoveredDay != nil

        return ZStack(alignment: .bottom) {
            Rectangle()
                .fill(Color.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if point.cost == nil {
                // Unknown day: a marker, not a zero-height bar that reads as $0.
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.secondary.opacity(0.35))
                    .frame(height: 2)
            } else {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(fill)
                    .frame(height: barHeight)
                    .opacity(dim ? 0.55 : 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(Self.dayAccessibilityLabel(for: point))
        .accessibilityAddTraits(.isButton)
        .focusable()
        .onTapGesture {
            hoveredDay = hoveredDay == point.day ? nil : point.day
        }
        .onHover { inside in
            if inside {
                hoveredDay = point.day
            } else if hoveredDay == point.day {
                hoveredDay = nil
            }
        }
    }

    private static func dayAccessibilityLabel(for point: DailyCostPoint) -> String {
        let day = shortDay(point.day)
        if let cost = point.cost {
            return "\(day), cost available"
        }
        return "\(day), cost unknown"
    }

    private func chartReadout(points: [DailyCostPoint], totalText: String) -> String {
        if let day = hoveredDay, let point = points.first(where: { $0.day == day }) {
            let cost = Formatters.formatCost(point.cost, style: model.currencyDisplayStyle)
            return "\(Self.shortDay(point.day)) · \(cost)"
        }
        return "7-day \(totalText)"
    }

    private func sparklineAccessibilityLabel(points: [DailyCostPoint]) -> String {
        let values = points
            .map { point in
                guard let cost = point.cost else {
                    return "\(Self.shortDay(point.day)) unknown"
                }
                let formatted = Formatters.formatCost(cost, style: model.currencyDisplayStyle)
                return "\(Self.shortDay(point.day)) \(formatted)"
            }
            .joined(separator: ", ")
        var label = "Daily cost, last 7 days: \(values)"
        if points.contains(where: { $0.cost == nil }) {
            label += ". Total is partial (some days unknown)"
        }
        if let limit = model.dailyCostWarning, limit > 0 {
            label += ". Threshold \(budgetLimitText)"
        }
        return label
    }

    // MARK: - Metrics list

    private var metricsCard: some View {
        let warnings = model.thresholdWarnings
        return GroupCard {
            MetricRow(title: "Tokens", value: model.tokensDisplay)
            RowSeparator()
            MetricRow(title: "Observations", value: model.observationsDisplay)
            RowSeparator()
            MetricRow(
                title: "Errors",
                value: model.errorCountDisplay,
                valueColor: model.hasErrors ? Color.red : nil
            )
            RowSeparator()
            MetricRow(title: "Avg latency", value: model.avgLatencyDisplay)
            RowSeparator()
            MetricRow(
                title: "P95 latency",
                value: model.p95LatencyDisplay,
                isWarning: warnings.p95Breached,
                warningLabel: "P95 latency above threshold",
                target: p95TargetText,
                progress: thresholdProgress(
                    value: model.snapshot.metrics.p95LatencyMs,
                    threshold: model.p95LatencyWarningMs
                )
            )
            RowSeparator()
            MetricRow(
                title: "Error rate",
                value: model.errorRateDisplay,
                isWarning: warnings.errorRateBreached,
                warningLabel: "Error rate above threshold",
                target: errorRateTargetText,
                progress: thresholdProgress(
                    value: model.snapshot.metrics.errorRate,
                    threshold: model.errorRateWarning
                )
            )
        }
    }

    private var p95TargetText: String? {
        model.p95LatencyWarningMs.map { "target \(Formatters.formatLatencyMs($0))" }
    }

    private var errorRateTargetText: String? {
        // `errorRateWarning` is a fraction in 0...1; formatPercent expects the same.
        model.errorRateWarning.map { "target \(Formatters.formatPercent($0))" }
    }

    /// Progress toward a configured ceiling (`nil` hides the row gauge).
    private func thresholdProgress(value: Double?, threshold: Double?) -> Double? {
        guard model.snapshot.refreshedAt != .distantPast else { return nil }
        guard let threshold, threshold > 0, let value, value.isFinite else { return nil }
        return value / threshold
    }

    // MARK: - Top models

    @ViewBuilder
    private var topModelsCard: some View {
        let items = model.snapshot.metrics.topModels
        if !items.isEmpty {
            let maxCost = items.map { $0.cost }.max() ?? 0
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Top models")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text("bars relative to largest")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }

                GroupCard {
                    ForEach(Array(items.enumerated()), id: \.element.id) { entry in
                        if entry.offset > 0 {
                            RowSeparator()
                        }
                        modelRow(
                            index: entry.offset,
                            item: entry.element,
                            fraction: maxCost > 0 ? entry.element.cost / maxCost : 0
                        )
                    }
                }
            }
        }
    }

    /// Name + cost on the first line, token usage on a caption line beneath;
    /// the cost share is drawn as a proportional fill behind the row.
    private func modelRow(index: Int, item: ModelCost, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("\(index + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(width: 9, alignment: .leading)
                Text(item.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.name)
                Spacer(minLength: 8)
                Text(model.formatModelCost(item.cost))
                    .font(.callout.weight(.semibold).monospacedDigit())
            }
            if let usage = Self.usageText(for: item) {
                Text(usage)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 15)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .leading) {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: Self.shareWidth(fraction: fraction, in: proxy.size.width))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(modelRowAccessibilityLabel(index: index, item: item))
    }

    /// "in 12.4K · out 3.1K · 42 obs" — whichever pieces the server provided.
    private static func usageText(for item: ModelCost) -> String? {
        var parts: [String] = []
        if let input = item.inputTokens {
            parts.append("in \(Formatters.formatCompactCount(input))")
        }
        if let output = item.outputTokens {
            parts.append("out \(Formatters.formatCompactCount(output))")
        }
        // Total is redundant next to an in/out split; show it only alone.
        if parts.isEmpty, let total = item.totalTokens {
            parts.append("\(Formatters.formatCompactCount(total)) tokens")
        }
        if let count = item.observationCount {
            parts.append("\(Formatters.formatIntegerCount(count)) obs")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func modelRowAccessibilityLabel(index: Int, item: ModelCost) -> String {
        var label = "Model \(index + 1): \(item.name), \(model.formatModelCost(item.cost))"
        if let usage = Self.usageText(for: item) {
            label += ", \(usage)"
        }
        return label
    }

    private static func shareWidth(fraction: Double, in total: CGFloat) -> CGFloat {
        let clamped: Double = min(max(fraction, 0), 1)
        return max(2, total * CGFloat(clamped))
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Per-section ages: each value's freshness is discoverable on its own.
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let now = timeline.date
                VStack(alignment: .leading, spacing: 2) {
                    metaRow(title: "Last activity", value: model.lastActivityDisplay)
                    metaRow(title: "Last refresh", value: model.lastRefreshDisplay)
                    ForEach(model.sectionFreshness, id: \.label) { entry in
                        if let date = entry.date {
                            metaRow(
                                title: entry.label,
                                value: Formatters.formatRelativeRefresh(date, now: now)
                            )
                        } else {
                            metaRow(title: entry.label, value: "—")
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 6) {
                FooterButton(
                    title: "Refresh",
                    systemImage: "arrow.clockwise",
                    help: "Refresh now (⌘R)",
                    accessibilityText: "Refresh",
                    shortcut: "r",
                    isDisabled: isLoading,
                    action: { model.refresh() }
                )
                FooterButton(
                    title: "Open Insights",
                    systemImage: "chart.xyaxis.line",
                    help: "Open Usage Insights (⌥⌘I)",
                    accessibilityText: "Open Usage Insights",
                    shortcut: nil,
                    isDisabled: false,
                    action: { showInsights() }
                )
                FooterButton(
                    title: "Open Langfuse",
                    systemImage: "safari",
                    help: "Open Langfuse in your browser",
                    accessibilityText: "Open Langfuse",
                    shortcut: nil,
                    isDisabled: false,
                    action: { model.openLangfuseInBrowser() }
                )

                Spacer(minLength: 0)

                FooterButton(
                    title: nil,
                    systemImage: "gearshape",
                    help: "Settings… (⌘,)",
                    accessibilityText: "Settings",
                    shortcut: ",",
                    isDisabled: false,
                    action: { showSettings() }
                )
                FooterButton(
                    title: nil,
                    systemImage: "power",
                    help: "Quit (⌘Q)",
                    accessibilityText: "Quit",
                    shortcut: "q",
                    isDisabled: false,
                    action: { model.quit() }
                )
            }
        }
    }

    private func metaRow(title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
    }

    // MARK: - Shared helpers

    private var isLoading: Bool {
        if case .loading = model.status { return true }
        // Manual refresh stays enabled while rate-limited (may extend the pause if still 429).
        return false
    }

    private func showSettings() {
        model.prepareSettingsForm()
        openSettings()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showInsights() {
        openWindow(id: InsightsWindow.sceneID)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func dayLabelColor(for point: DailyCostPoint) -> Color {
        if Calendar.current.isDateInToday(point.day) { return Color.accentColor }
        if hoveredDay == point.day { return Color.secondary }
        return Color.secondary.opacity(0.55)
    }

    /// Chart y-scale: the tallest bar, stretched to include a nearby threshold.
    /// A far-away threshold is ignored so the bars keep their resolution.
    private static func chartScale(barMax: Double, threshold: Double?) -> Double {
        guard barMax > 0, let threshold = threshold, threshold > 0 else { return barMax }
        let capped: Double = min(threshold, barMax * 1.5)
        return max(barMax, capped)
    }

    /// Height, above the baseline, of the threshold rule (`nil` = off-chart).
    /// Clamped one point below the top so a threshold equal to the scale stays visible.
    private static func thresholdOffset(barMax: Double, scale: Double, threshold: Double?) -> CGFloat? {
        guard barMax > 0, scale > 0, let threshold = threshold, threshold > 0, threshold <= scale else {
            return nil
        }
        let ratio: Double = threshold / scale
        return min(chartHeight * CGFloat(ratio), chartHeight - 1)
    }

    private static func barHeight(cost: Double, scale: Double) -> CGFloat {
        guard scale > 0, cost > 0 else { return 2 }
        let ratio: Double = cost / scale
        let raw: CGFloat = CGFloat(ratio) * chartHeight
        let floored: CGFloat = max(3, raw)
        return min(chartHeight, floored)
    }

    private static func barColor(cost: Double, threshold: Double?, isToday: Bool, isHovered: Bool) -> Color {
        if let threshold, threshold > 0, cost >= threshold {
            return Color.orange
        }
        if isToday { return Color.accentColor }
        if isHovered { return Color.accentColor.opacity(0.65) }
        return Color.secondary.opacity(0.45)
    }

    private static func veryShortWeekday(_ date: Date) -> String {
        let calendar = Calendar.current
        let index = calendar.component(.weekday, from: date) - 1
        let symbols = calendar.veryShortWeekdaySymbols
        guard index >= 0, index < symbols.count else { return "" }
        return symbols[index]
    }

    private static func shortDay(_ date: Date) -> String {
        shortDayFormatter.string(from: date)
    }

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEd")
        return formatter
    }()
}

// MARK: - Status tint

private extension ConnectionStatus {
    /// Accent for the header capsule.
    var tint: Color {
        switch self {
        case .ok: return .green
        case .loading: return .accentColor
        case .error: return .red
        case .rateLimited: return .orange
        case .offline, .idle: return .secondary
        }
    }
}

// MARK: - Status capsule

/// One compact, tinted capsule that carries the whole connection status,
/// including the indeterminate spinner while refreshing.
private struct StatusChip: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: 4) {
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: status.systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(shortText)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(status.tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(fill)
        )
        .help(status.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var isLoading: Bool {
        if case .loading = status { return true }
        return false
    }

    private var shortText: String {
        switch status {
        case .idle: return "Idle"
        case .loading: return "Refreshing"
        case .ok: return "Connected"
        case .error: return "Error"
        case .offline: return "Offline"
        case .rateLimited: return "Rate limited"
        }
    }

    private var fill: Color {
        switch status {
        case .ok: return Color.green.opacity(0.14)
        case .loading: return Color.accentColor.opacity(0.14)
        case .error: return Color.red.opacity(0.14)
        case .rateLimited: return Color.orange.opacity(0.16)
        case .offline, .idle: return Color.primary.opacity(0.07)
        }
    }

    private var accessibilityText: String {
        if case .error(let message) = status {
            return "Status: Error, \(message)"
        }
        return "Status: \(status.label)"
    }
}

// MARK: - Notices

private enum NoticeRole {
    case critical
    case caution
    case info

    var tint: Color {
        switch self {
        case .critical: return .red
        case .caution: return .orange
        case .info: return .secondary
        }
    }

    var fill: Color {
        switch self {
        case .critical: return Color.red.opacity(0.10)
        case .caution: return Color.orange.opacity(0.12)
        case .info: return Color.primary.opacity(0.05)
        }
    }

    var textColor: Color {
        switch self {
        case .critical, .caution: return .primary
        case .info: return .secondary
        }
    }

    var accessibilityPrefix: String {
        switch self {
        case .critical: return "Error"
        case .caution: return "Warning"
        case .info: return "Note"
        }
    }
}

private struct PopoverNotice: Identifiable {
    enum Action {
        case openSettings
        case retryNow
    }

    let icon: String
    let text: String
    let role: NoticeRole
    var action: Action? = nil
    var actionTitle: String? = nil

    var id: String { icon + text }
}

private struct NoticeRow: View {
    let notice: PopoverNotice
    var onAction: ((PopoverNotice.Action) -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: notice.icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(notice.role.tint)
                .padding(.top, 1)
            Text(notice.text)
                .font(.caption)
                .foregroundStyle(notice.role.textColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action = notice.action, let title = notice.actionTitle {
                Button(title) {
                    onAction?(action)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(notice.role.fill)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(notice.role.accessibilityPrefix): \(notice.text)")
    }
}

// MARK: - Budget bar

/// CodexBar-style labeled limit bar: caption row ("Daily budget" / "38% of
/// $20.00 · $12.40 left") over a thin tinted track.
private struct BudgetBar: View {
    let fraction: Double
    let breached: Bool
    let limitText: String
    let remainingText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Daily budget")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(captionText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(breached ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    Capsule(style: .continuous)
                        .fill(breached ? Color.orange : Color.accentColor)
                        .frame(width: fillWidth(in: proxy.size.width))
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily budget: \(captionText)")
    }

    private var captionText: String {
        var text = "\(percentText) of \(limitText)"
        if let remainingText {
            text += " · \(remainingText)"
        }
        return text
    }

    private var percentText: String {
        let percent: Double = fraction * 100
        if percent >= 999 { return "999+%" }
        return String(format: "%.0f%%", percent)
    }

    private func fillWidth(in total: CGFloat) -> CGFloat {
        let clamped: Double = min(max(fraction, 0), 1)
        return max(3, total * CGFloat(clamped))
    }
}

// MARK: - Grouped list chrome

/// System-settings-style inset group: subtle rounded fill around a column of
/// rows separated by hairlines.
private struct GroupCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct RowSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 1)
            .padding(.leading, 10)
            .accessibilityHidden(true)
    }
}

// MARK: - Metric row

/// Label-left / value-right row; threshold rows add a "target …" caption and
/// a thin progress gauge underneath.
private struct MetricRow: View {
    let title: String
    let value: String
    var valueColor: Color? = nil
    var isWarning: Bool = false
    var warningLabel: String = "Above threshold"
    /// Optional configured-target caption, e.g. "target 2.0 s".
    var target: String? = nil
    /// Optional progress toward the configured ceiling.
    var progress: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let target {
                    Text(target)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(value)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isWarning ? Color.orange : (valueColor ?? Color.primary))
                    .lineLimit(1)
            }
            if let progress {
                GaugeBar(fraction: progress)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var label = "\(title): \(value)"
        if isWarning {
            label += ", \(warningLabel)"
        }
        if let target {
            label += ", \(target)"
        }
        return label
    }
}

// MARK: - Threshold gauge

/// Thin capsule pair showing progress toward a configured ceiling; turns
/// orange once the ceiling is reached.
private struct GaugeBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                Capsule(style: .continuous)
                    .fill(fraction >= 1 ? Color.orange : Color.accentColor.opacity(0.55))
                    .frame(width: fillWidth(in: proxy.size.width))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    private func fillWidth(in total: CGFloat) -> CGFloat {
        let clamped: Double = min(max(fraction, 0), 1)
        return max(2, total * CGFloat(clamped))
    }
}

// MARK: - Footer button

/// Toolbar-style chip: plain button with a hover highlight, tooltip and an
/// explicit accessibility label so icon-only actions stay discoverable.
private struct FooterButton: View {
    let title: String?
    let systemImage: String
    let help: String
    let accessibilityText: String
    let shortcut: KeyEquivalent?
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        if let shortcut = shortcut {
            button.keyboardShortcut(shortcut, modifiers: .command)
        } else {
            button
        }
    }

    @ViewBuilder
    private var button: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                if let title = title {
                    Text(title)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            .frame(height: 15)
            .padding(.horizontal, title == nil ? 8 : 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovering && !isDisabled ? 0.12 : 0.06))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(help)
        .accessibilityLabel(accessibilityText)
    }
}
