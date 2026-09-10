import SwiftUI

/// Compact contribution heatmap for the menu-bar popover: the trailing weeks
/// of activity at a glance, plus a usage readout and the account closest to
/// its limit. Cells use a fixed geometry so the grid always renders; tapping
/// "Open" reveals the full interactive window.
struct PopoverInsightsSection: View {
    @ObservedObject var viewModel: InsightsViewModel
    let onOpenInsights: () -> Void

    /// Day under the pointer, driving the live detail readout.
    @State private var hoveredDay: InsightsPreviewDay?

    /// Weeks shown, sized to fill the card edge-to-edge.
    private let weeksToShow = 20
    private let cellSize: CGFloat = 12
    private let cellSpacing: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            statsRow
            heatmapStrip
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

    // MARK: - Inline stats

    private var statsRow: some View {
        HStack(spacing: 0) {
            if let today = viewModel.card(id: "todayTokens"), let value = today.measure.value {
                statFigure(value: InsightsFormatting.displayValue(value: value, unit: today.measure.unit), label: "today")
            }
            statDivider
            if let period = viewModel.card(id: "periodTokens"), let value = period.measure.value {
                statFigure(value: InsightsFormatting.displayValue(value: value, unit: period.measure.unit), label: "period")
            }
            if let days = viewModel.card(id: "activeDays"), let value = days.measure.value {
                statDivider
                statFigure(value: InsightsFormatting.displayValue(value: value, unit: .days), label: "active days")
            }
            if let closest = closestToLimit {
                statDivider
                VStack(alignment: .leading, spacing: 1) {
                    Text(InsightsFormatting.percentString(closest.used))
                        .font(InsightsTheme.monoCompact)
                        .foregroundStyle(InsightsTheme.quotaBarColor(usedPercent: closest.used))
                    Text("closest limit")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(closest.account.displayName) \(closest.window.label) at \(InsightsFormatting.percentString(closest.used)) used — closest to its limit")
            }
        }
    }

    private func statFigure(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(InsightsTheme.monoCompact)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(value) \(label)")
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(width: 1, height: 24)
            .padding(.horizontal, 8)
            .accessibilityHidden(true)
    }

    // MARK: - Compact heatmap

    private var heatmapStrip: some View {
        let model = HeatmapGridModel(days: viewModel.heatmapDays, timeZone: viewModel.reportingTimeZone)
        let weeks = Array(model.weeks.suffix(weeksToShow))
        let scale = viewModel.heatmapScaleMax

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: cellSpacing) {
                ForEach(weeks) { week in
                    VStack(spacing: cellSpacing) {
                        ForEach(week.cells) { cell in
                            stripCell(cell: cell, scale: scale)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            // Live detail readout under the pointer.
            Text(detailReadout)
                .font(InsightsTheme.monoCompactSmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: 12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stripAccessibility)
    }

    private var detailReadout: String {
        guard let day = hoveredDay else { return " " }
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
            Color.clear.frame(width: cellSize, height: cellSize)
        case .day(let day):
            let isFuture = viewModel.isFutureDay(day.day)
            let isHovered = hoveredDay?.day == day.day
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(stripFill(day: day, scale: scale, isFuture: isFuture))
                .overlay(stripStroke(day: day, isFuture: isFuture))
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(isHovered ? Color.primary.opacity(0.7) : Color.clear, lineWidth: 1)
                )
                .frame(width: cellSize, height: cellSize)
                .scaleEffect(isHovered ? 1.15 : 1)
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
            RoundedRectangle(cornerRadius: 3, style: .continuous)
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
