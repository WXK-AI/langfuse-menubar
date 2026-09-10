import SwiftUI

/// Compact contribution heatmap for the menu-bar popover: the trailing weeks
/// of activity at a glance, plus a one-line usage readout and the account
/// closest to its limit. Tapping "Open Insights" reveals the full window.
///
/// Cells are read-only here (the full interactive grid lives in the window);
/// the whole section is one accessibility element with a rich label, and the
/// explicit action opens Insights.
struct PopoverInsightsSection: View {
    @ObservedObject var viewModel: InsightsViewModel
    let onOpenInsights: () -> Void

    /// Day currently hovered in the strip — drives the detail readout below.
    @State private var hoveredDay: InsightsPreviewDay?

    /// Weeks shown in the compact strip.
    private let weeksToShow = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            heatmapStrip
            readout
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: InsightsTheme.innerRadius, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: InsightsTheme.innerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Text("Usage Insights")
                .font(.caption.weight(.semibold))
            if viewModel.isDemo {
                InsightsTag(text: "Demo", tint: .orange)
                    .scaleEffect(0.9)
            }
            Spacer(minLength: 4)
            Button {
                onOpenInsights()
            } label: {
                HStack(spacing: 3) {
                    Text("Open")
                        .font(.caption2.weight(.medium))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open Usage Insights (⌥⌘I)")
        }
    }

    // MARK: - Compact heatmap

    private var heatmapStrip: some View {
        let model = HeatmapGridModel(days: viewModel.heatmapDays, timeZone: viewModel.reportingTimeZone)
        let weeks = Array(model.weeks.suffix(weeksToShow))
        let scale = viewModel.heatmapScaleMax

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 2.5) {
                ForEach(weeks) { week in
                    VStack(spacing: 2.5) {
                        ForEach(week.cells) { cell in
                            stripCell(cell: cell, scale: scale)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            // Hover detail readout: exact date, value, coverage.
            Text(hoverReadout)
                .font(InsightsTheme.monoCompactSmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: 12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stripAccessibility)
    }

    private var hoverReadout: String {
        guard let day = hoveredDay else {
            return "Hover a day for details"
        }
        let date = InsightsFormatting.fullDay(day.day, timeZone: viewModel.reportingTimeZone)
        if let value = day.value {
            var text = "\(date): \(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(viewModel.heatmapUnit, value: value))"
            if day.coverage == .partial { text += " (partial)" }
            return text
        }
        return "\(date): no recorded history"
    }

    @ViewBuilder
    private func stripCell(cell: HeatmapCell, scale: Double) -> some View {
        switch cell {
        case .padding:
            Color.clear.frame(width: InsightsTheme.popoverCellSize, height: InsightsTheme.popoverCellSize)
        case .day(let day):
            let isFuture = viewModel.isFutureDay(day.day)
            let isHovered = hoveredDay?.day == day.day
            RoundedRectangle(cornerRadius: InsightsTheme.popoverCellRadius, style: .continuous)
                .fill(stripFill(day: day, scale: scale, isFuture: isFuture))
                .overlay(stripStroke(day: day, isFuture: isFuture))
                .overlay(
                    RoundedRectangle(cornerRadius: InsightsTheme.popoverCellRadius, style: .continuous)
                        .strokeBorder(isHovered ? Color.primary.opacity(0.6) : Color.clear, lineWidth: 1)
                )
                .frame(width: InsightsTheme.popoverCellSize, height: InsightsTheme.popoverCellSize)
                .scaleEffect(isHovered ? 1.2 : 1)
                .help(stripTooltip(day: day))
                .onHover { inside in
                    hoveredDay = inside ? day : (hoveredDay?.day == day.day ? nil : hoveredDay)
                }
        }
    }

    private func stripFill(day: InsightsPreviewDay, scale: Double, isFuture: Bool) -> Color {
        if isFuture { return InsightsTheme.futureFill }
        guard let value = day.value else { return InsightsTheme.unknownFill }
        guard value > 0, scale > 0 else { return InsightsTheme.heatmapFill(fraction: 0) }
        let boosted = 0.15 + 0.85 * pow(value / scale, 0.35)
        return InsightsTheme.heatmapFill(fraction: boosted)
    }

    @ViewBuilder
    private func stripStroke(day: InsightsPreviewDay, isFuture: Bool) -> some View {
        if day.value == nil && !isFuture {
            RoundedRectangle(cornerRadius: InsightsTheme.popoverCellRadius, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 0.8, dash: [1.5, 1.5]))
                .foregroundStyle(InsightsTheme.unknownStroke)
        }
    }

    private func stripTooltip(day: InsightsPreviewDay) -> String {
        let date = InsightsFormatting.fullDay(day.day, timeZone: viewModel.reportingTimeZone)
        if let value = day.value {
            return "\(date): \(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(viewModel.heatmapUnit, value: value))"
        }
        return "\(date): no recorded history"
    }

    // MARK: - Readout

    private var readout: some View {
        HStack(spacing: 8) {
            if let today = viewModel.card(id: "todayTokens"), let value = today.measure.value {
                readoutFigure(
                    value: InsightsFormatting.displayValue(value: value, unit: today.measure.unit),
                    label: "today"
                )
            }
            if let period = viewModel.card(id: "periodTokens"), let value = period.measure.value {
                readoutFigure(
                    value: InsightsFormatting.displayValue(value: value, unit: period.measure.unit),
                    label: "period"
                )
            }
            Spacer(minLength: 4)
            if let closest = closestToLimit {
                closestLimitView(closest)
            }
        }
    }

    private func readoutFigure(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(InsightsTheme.monoCompact)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    /// The single account nearest its limit — never a combined percentage.
    private var closestToLimit: (account: InsightsPreviewQuotaAccount, window: InsightsPreviewQuotaWindow, used: Double)? {
        var best: (InsightsPreviewQuotaAccount, InsightsPreviewQuotaWindow, Double)?
        for account in viewModel.quotaAccounts {
            for window in account.windows {
                guard let used = window.usedPercent else { continue }
                if best == nil || used > best!.2 {
                    best = (account, window, used)
                }
            }
        }
        return best
    }

    private func closestLimitView(_ item: (account: InsightsPreviewQuotaAccount, window: InsightsPreviewQuotaWindow, used: Double)) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(InsightsFormatting.percentString(item.used))
                .font(InsightsTheme.monoCompact)
                .foregroundStyle(InsightsTheme.quotaBarColor(usedPercent: item.used))
            Text("closest limit")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.account.displayName) \(item.window.label) at \(InsightsFormatting.percentString(item.used)) used — closest to its limit")
    }

    private var stripAccessibility: String {
        let days = viewModel.heatmapDays.suffix(weeksToShow * 7)
        let known = days.compactMap(\.value)
        let active = known.filter { $0 > 0 }.count
        let unknown = days.filter { $0.value == nil }.count
        var text = "Recent activity: \(active) active day\(active == 1 ? "" : "s") in the last \(weeksToShow) weeks"
        if unknown > 0 { text += ", \(unknown) without recorded history" }
        return text
    }
}
