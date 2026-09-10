import SwiftUI

/// Overview: a dense, glanceable dashboard that fits the default window
/// without scrolling. Six metric cards, the contribution heatmap with a
/// selected-day rail, a compact trend, the account closest to its limit,
/// per-source status chips, and observations. Content switches to a scroll
/// view only when the window is too short to fit everything.
struct InsightsOverviewView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 700
            Group {
                if compact {
                    ScrollView { dashboard }
                } else {
                    dashboard
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = viewModel.loadError, viewModel.snapshot == nil {
                InsightsEmptyState(
                    systemImage: "exclamationmark.triangle",
                    title: "Could not load usage data",
                    message: error,
                    actionTitle: "Retry",
                    action: { viewModel.refresh() }
                )
            } else if viewModel.snapshot == nil, !viewModel.isLoading {
                InsightsEmptyState(
                    systemImage: "tray",
                    title: "No snapshot loaded",
                    message: "Load a snapshot to see usage. Demo datasets are labeled; live values arrive from the backend provider."
                )
            } else {
                if let error = viewModel.loadError {
                    InsightsNoticeRow(icon: "exclamationmark.triangle", text: error, role: .warning, actionTitle: "Retry", action: { viewModel.refresh() })
                }
                cardGrid
                if let notice = viewModel.coverageNotice {
                    InsightsNoticeRow(icon: "info.circle", text: notice, role: .info, actionTitle: nil, action: nil)
                }
                heatmapRow
                trendRow
                bottomRow
            }
        }
    }

    // MARK: - Metric cards (responsive grid)

    /// Adaptive columns: cards get at least ~150pt, so titles and details are
    /// never squeezed into six equal truncated columns at any window width.
    private var cardColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 10, alignment: .top)]
    }

    private var cardGrid: some View {
        LazyVGrid(columns: cardColumns, alignment: .leading, spacing: 10) {
            ForEach(viewModel.summaryCards) { card in
                SummaryCard(card: card)
            }
            DerivedMetricCard(model: streakCard)
            DerivedMetricCard(model: peakCard)
        }
    }

    // MARK: - Heatmap + selected-day rail

    private var heatmapRow: some View {
        HStack(alignment: .top, spacing: 10) {
            ContributionHeatmap(viewModel: viewModel)
            SelectedDayPanel(viewModel: viewModel)
                .frame(width: 230)
        }
        .frame(minHeight: 190)
    }

    // MARK: - Trend

    private var trendRow: some View {
        UsageTrendChart(viewModel: viewModel)
            .frame(minHeight: 150)
    }

    // MARK: - Bottom: closest limit + sources + observations

    private var bottomRow: some View {
        HStack(alignment: .top, spacing: 10) {
            ClosestLimitCard(viewModel: viewModel)
            SourceStatusCard(viewModel: viewModel)
            if !viewModel.insights.isEmpty {
                ObservationsCard(viewModel: viewModel)
            }
        }
    }

    // MARK: - Derived metrics

    private var streakCard: DerivedMetricCard.Model {
        switch viewModel.currentStreak {
        case .unavailable(let reason):
            return DerivedMetricCard.Model(
                title: "Current streak", value: "—", unit: "",
                subtitle: reason, systemImage: "flame.fill", tint: .gray, isDimmed: true
            )
        case .partial(let text, let reason):
            return DerivedMetricCard.Model(
                title: "Current streak", value: text, unit: "days",
                subtitle: reason, systemImage: "flame.fill", tint: .orange, isDimmed: false
            )
        case .measured(let text):
            let n = Int(text) ?? 0
            return DerivedMetricCard.Model(
                title: "Current streak", value: text, unit: n == 1 ? "day" : "days",
                subtitle: n == 0 ? "No consecutive active days" : "Consecutive active days",
                systemImage: "flame.fill", tint: .orange, isDimmed: false
            )
        }
    }

    private var peakCard: DerivedMetricCard.Model {
        guard let peak = viewModel.peakDay else {
            return DerivedMetricCard.Model(
                title: "Peak day", value: "—", unit: "",
                subtitle: "No recorded activity", systemImage: "chart.line.uptrend.xyaxis",
                tint: .gray, isDimmed: true
            )
        }
        let date = InsightsFormatting.shortDay(peak.day, timeZone: viewModel.reportingTimeZone)
        return DerivedMetricCard.Model(
            title: "Peak day",
            value: InsightsFormatting.axisValue(peak.value, unit: viewModel.heatmapUnit),
            unit: InsightsFormatting.unitNoun(viewModel.heatmapUnit),
            subtitle: date, systemImage: "chart.line.uptrend.xyaxis",
            tint: InsightsTheme.accent, isDimmed: false
        )
    }
}

/// A small icon-led metric card for values derived on-device (streak, peak).
struct DerivedMetricCard: View {
    struct Model {
        let title: String
        let value: String
        let unit: String
        let subtitle: String
        let systemImage: String
        let tint: Color
        /// Dimmed marks an unavailable value (distinct from a measured one).
        let isDimmed: Bool
    }

    let model: Model

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: model.systemImage)
                        .font(.caption2)
                        .foregroundStyle(model.tint)
                        .accessibilityHidden(true)
                    Text(model.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(model.value)
                        .font(InsightsTheme.cardValueFont)
                        .monospacedDigit()
                        .foregroundStyle(model.isDimmed ? .tertiary : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if !model.unit.isEmpty {
                        Text(model.unit)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Text(model.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.title): \(model.value) \(model.unit), \(model.subtitle)")
    }
}

/// The single account nearest its provider-reported limit.
struct ClosestLimitCard: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 8) {
                Label("Closest to limit", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.caption.weight(.semibold))
                if let item = closest {
                    TruncatedLabel(text: item.account.displayName, font: .callout)
                    Text(item.window.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(InsightsFormatting.percentString(item.used))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(InsightsTheme.quotaBarColor(usedPercent: item.used))
                        if let remaining = InsightsFormatting.remainingPercent(usedPercent: item.used) {
                            Text("\(InsightsFormatting.percentString(remaining)) left")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    QuotaMiniBar(usedPercent: item.used)
                    if let reset = InsightsFormatting.resetText(resetAt: item.window.resetAt, now: viewModel.now) {
                        Text(reset)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Text("No quota reported")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var closest: (account: InsightsPreviewQuotaAccount, window: InsightsPreviewQuotaWindow, used: Double)? {
        var best: (InsightsPreviewQuotaAccount, InsightsPreviewQuotaWindow, Double)?
        for account in viewModel.quotaAccounts {
            for window in account.windows {
                guard let used = window.usedPercent else { continue }
                if best == nil || used > best!.2 { best = (account, window, used) }
            }
        }
        return best
    }
}

/// Compact quota bar reused in summary surfaces.
struct QuotaMiniBar: View {
    let usedPercent: Double?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(InsightsTheme.quotaBarColor(usedPercent: usedPercent))
                    .frame(width: proxy.size.width * InsightsFormatting.clampedBarFraction(usedPercent: usedPercent))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// Per-source connection state at a glance.
struct SourceStatusCard: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 6) {
                Label("Sources", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                if viewModel.sources.isEmpty {
                    Text("No sources")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(viewModel.sources) { source in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(InsightsTheme.stateColor(source.state))
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            TruncatedLabel(text: source.displayName, font: .caption)
                            Spacer(minLength: 4)
                            Text(stateLabel(source.state))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(source.displayName): \(stateLabel(source.state))")
                    }
                }
            }
        }
    }

    private func stateLabel(_ state: InsightsPreviewSourceState) -> String {
        switch state {
        case .connected: return "Connected"
        case .collecting: return "Collecting"
        case .stale: return "Stale"
        case .offline: return "Offline"
        case .authRequired: return "Sign in"
        case .unsupported: return "Unsupported"
        case .disconnected: return "Disconnected"
        }
    }
}

/// Evidence-based observations.
struct ObservationsCard: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 6) {
                Label("Observations", systemImage: "lightbulb")
                    .font(.caption.weight(.semibold))
                ForEach(viewModel.insights) { insight in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(insight.title)
                            .font(.caption.weight(.medium))
                        Text(insight.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Detail panel for the selected heatmap day: exact value, unit, coverage,
/// and contributing sources. Restores the period view via Clear.
struct SelectedDayPanel: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsPanel {
            if let selected = viewModel.selectedDaySummary {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Day details")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button("Clear") { viewModel.clearDaySelection() }
                            .controlSize(.small)
                            .accessibilityLabel("Clear day selection")
                    }

                    Text(selected.fullDate)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let value = selected.day.value {
                        Text(InsightsFormatting.grouped(value))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text(InsightsFormatting.unitNoun(viewModel.heatmapUnit, value: value))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("No recorded history")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text("Unknown is not zero.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    InsightsTag(
                        text: InsightsFormatting.coverageLabel(selected.day.coverage),
                        systemImage: selected.day.coverage == .complete ? "checkmark.circle" : "circle.lefthalf.filled",
                        tint: selected.day.coverage == .complete ? .green : .orange
                    )

                    let contributors = viewModel.contributorNames(for: selected.day)
                    if !contributors.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sources")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            ForEach(contributors, id: \.self) { name in
                                TruncatedLabel(text: name, font: .caption)
                            }
                        }
                    }

                    if let notice = viewModel.selectionCoverageNotice {
                        Text(notice)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Day details")
                        .font(.caption.weight(.semibold))
                    Text("Select a day to see its exact value, coverage, and sources.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
