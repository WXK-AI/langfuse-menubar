import SwiftUI

/// GitHub-style contribution heatmap: seven weekday rows, week columns, month
/// labels, intensity legend, hover + click selection, and full keyboard /
/// VoiceOver support. Cells are real buttons.
///
/// Visual vocabulary (redundant, never color-only):
/// - Measured value: accent fill at a stable intensity.
/// - Measured zero: faint neutral fill ("0" is data).
/// - Unknown history: dashed outline over empty fill (never read as zero).
/// - Partial coverage: measured fill + corner tick.
/// - Future day: disabled, dimmed.
struct ContributionHeatmap: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsCard {
            VStack(alignment: .leading, spacing: 10) {
                header
                grid
                legend
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Activity")
                .font(.callout.weight(.semibold))
            Text("· \(viewModel.metric.title.lowercased()) per day")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let selected = viewModel.selectedDaySummary {
                Button {
                    viewModel.clearDaySelection()
                } label: {
                    Label("Clear \(InsightsFormatting.shortDay(selected.day.day, timeZone: viewModel.reportingTimeZone))", systemImage: "xmark.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear day selection")
            }
        }
    }

    // MARK: - Grid

    /// Weeks shown. The grid stretches to fill the card width; only when the
    /// range is too long to fit at the minimum cell size does it scroll.
    private var grid: some View {
        let model = HeatmapGridModel(days: viewModel.heatmapDays, timeZone: viewModel.reportingTimeZone)
        let scale = viewModel.heatmapScaleMax
        return HStack(alignment: .top, spacing: 4) {
            weekdayLabels
            GeometryReader { proxy in
                let cell = cellSize(for: proxy.size.width, weeks: model.weeks.count)
                let needsScroll = contentWidth(weeks: model.weeks.count, cell: InsightsTheme.cellSize) > proxy.size.width
                Group {
                    if needsScroll {
                        ScrollView(.horizontal) {
                            gridContent(model: model, scale: scale, cell: InsightsTheme.cellSize)
                        }
                        .scrollIndicators(.hidden)
                    } else {
                        gridContent(model: model, scale: scale, cell: cell)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func gridContent(model: HeatmapGridModel, scale: Double, cell: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            monthRow(model: model, cell: cell)
            HStack(alignment: .top, spacing: InsightsTheme.cellSpacing) {
                ForEach(model.weeks) { week in
                    VStack(spacing: InsightsTheme.cellSpacing) {
                        ForEach(week.cells) { cellData in
                            cellView(cell: cellData, scale: scale, size: cell)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func contentWidth(weeks: Int, cell: CGFloat) -> CGFloat {
        guard weeks > 0 else { return 0 }
        return CGFloat(weeks) * cell + InsightsTheme.cellSpacing * CGFloat(weeks - 1)
    }

    /// Largest cell that lets every week fit the width, capped so cells stay
    /// crisp; the caller switches to scrolling when even the base size overflows.
    private func cellSize(for width: CGFloat, weeks: Int) -> CGFloat {
        guard weeks > 0 else { return InsightsTheme.cellSize }
        let spacing = InsightsTheme.cellSpacing * CGFloat(weeks - 1)
        let available = width - spacing
        let fit = floor(available / CGFloat(weeks))
        return min(max(fit, 9), 16)
    }

    private func monthRow(model: HeatmapGridModel, cell: CGFloat) -> some View {
        HStack(spacing: InsightsTheme.cellSpacing) {
            ForEach(model.weeks) { week in
                Text(week.monthLabel ?? "")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: cell, alignment: .leading)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var weekdayLabels: some View {
        VStack(spacing: InsightsTheme.cellSpacing) {
            // Spacer matching the month-label row so rows align with columns.
            Text(" ")
                .font(.caption2)
                .frame(height: 14)
            ForEach(0..<7, id: \.self) { row in
                Text(row == 1 ? "M" : row == 3 ? "W" : row == 5 ? "F" : "")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: InsightsTheme.cellSize, alignment: .leading)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func cellView(cell: HeatmapCell, scale: Double, size: CGFloat) -> some View {
        switch cell {
        case .padding:
            Color.clear
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        case .day(let day):
            HeatmapDayButton(
                day: day,
                scaleMax: scale,
                size: size,
                isFuture: viewModel.isFutureDay(day.day),
                isSelected: viewModel.selectedDay == day.day,
                timeZone: viewModel.reportingTimeZone,
                unit: viewModel.heatmapUnit,
                contributors: viewModel.contributorNames(for: day),
                onSelect: { viewModel.selectDay(day.day) },
                onMove: { delta in
                    if let next = viewModel.moveDaySelection(from: day.day, byDays: delta) {
                        viewModel.selectDay(next)
                    }
                }
            )
        }
    }

    // MARK: - Legend

    private var legend: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text("Less")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                ForEach([0, 0.2, 0.4, 0.6, 0.8, 1.0], id: \.self) { fraction in
                    RoundedRectangle(cornerRadius: InsightsTheme.cellRadius, style: .continuous)
                        .fill(InsightsTheme.heatmapFill(fraction: fraction))
                        .frame(width: 10, height: 10)
                }
                Text("More")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Intensity scale from less to more \(InsightsFormatting.unitNoun(viewModel.heatmapUnit)); maximum \(InsightsFormatting.axisValue(viewModel.heatmapScaleMax, unit: viewModel.heatmapUnit)) per day")

            legendSwatch(label: "No history") {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .foregroundStyle(InsightsTheme.unknownStroke)
                    .frame(width: 10, height: 10)
            }
            legendSwatch(label: "Partial") {
                PartialCellMark(size: 10)
            }

            Spacer()

            if let scale = Optional(viewModel.heatmapScaleMax), scale > 0 {
                Text("Peak \(InsightsFormatting.axisValue(scale, unit: viewModel.heatmapUnit)) \(InsightsFormatting.unitNoun(viewModel.heatmapUnit))/day")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func legendSwatch<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4) {
            content()
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Day button

struct HeatmapDayButton: View {
    let day: InsightsPreviewDay
    let scaleMax: Double
    var size: CGFloat = InsightsTheme.cellSize
    let isFuture: Bool
    let isSelected: Bool
    let timeZone: TimeZone
    let unit: InsightsPreviewUnit
    let contributors: [String]
    let onSelect: () -> Void
    let onMove: (Int) -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay(strokeOverlay)
                    .frame(width: size, height: size)
                if day.coverage == .partial {
                    PartialCellMark(size: size)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .scaleEffect(isHovered && !isFuture ? 1.2 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(isFuture ? "Future date" : "Activates to show day details")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onMove(1)
            case .decrement: onMove(-1)
            @unknown default: break
            }
        }
        // Arrow-key navigation across the reporting calendar.
        .onMoveCommand { direction in
            switch direction {
            case .left: onMove(-1)
            case .right: onMove(1)
            case .up: onMove(-7)
            case .down: onMove(7)
            default: break
            }
        }
    }

    private var cornerRadius: CGFloat {
        max(2.5, size * 0.28)
    }

    private var fill: Color {
        if isFuture { return InsightsTheme.futureFill }
        guard let value = day.value else { return InsightsTheme.unknownFill }
        guard value > 0, scaleMax > 0 else { return InsightsTheme.heatmapFill(fraction: 0) }
        // Quantized log-ish ramp keeps small values visible next to peaks.
        let fraction = value / scaleMax
        let boosted = 0.15 + 0.85 * pow(fraction, 0.35)
        return InsightsTheme.heatmapFill(fraction: boosted)
    }

    @ViewBuilder
    private var strokeOverlay: some View {
        if day.value == nil && !isFuture {
            RoundedRectangle(cornerRadius: InsightsTheme.cellRadius, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .foregroundStyle(InsightsTheme.unknownStroke)
        }
    }

    private var tooltip: String {
        let date = InsightsFormatting.fullDay(day.day, timeZone: timeZone)
        switch (day.value, day.coverage) {
        case (let value?, .complete):
            return "\(date): \(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(unit, value: value))"
        case (let value?, .partial):
            return "\(date): \(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(unit, value: value)) (partial coverage)"
        default:
            return "\(date): no recorded history"
        }
    }

    private var accessibilityText: String {
        let date = InsightsFormatting.fullDay(day.day, timeZone: timeZone)
        var parts = [date]
        if let value = day.value {
            parts.append("\(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(unit, value: value))")
        } else {
            parts.append("no recorded history")
        }
        switch day.coverage {
        case .partial: parts.append("partial coverage")
        case .unavailable: parts.append("coverage unavailable")
        case .complete: break
        }
        if !contributors.isEmpty {
            parts.append("from " + contributors.joined(separator: ", "))
        }
        if isFuture { parts.append("future date, unavailable") }
        return parts.joined(separator: ", ")
    }
}

/// Diagonal corner tick marking partial coverage — a shape cue, not a color.
struct PartialCellMark: View {
    let size: CGFloat

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: size, y: 0))
            path.addLine(to: CGPoint(x: size, y: size * 0.45))
            path.addLine(to: CGPoint(x: size * 0.55, y: 0))
            path.closeSubpath()
        }
        .fill(Color.primary.opacity(0.55))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Grid model

/// One cell position: leading padding aligns the first day to its weekday.
enum HeatmapCell: Identifiable {
    case padding(id: String)
    case day(InsightsPreviewDay)

    var id: String {
        switch self {
        case .padding(let id): return id
        case .day(let day): return day.day
        }
    }
}

struct HeatmapWeek: Identifiable {
    let id: Int
    var monthLabel: String?
    var cells: [HeatmapCell]
}

/// Lays contract days into week columns (Sunday-first, matching the macOS
/// reporting calendar) and derives month labels from the first week that
/// contains a new month.
struct HeatmapGridModel {
    let weeks: [HeatmapWeek]

    init(days: [InsightsPreviewDay], timeZone: TimeZone) {
        let calendar = InsightsFormatting.gregorian(timeZone: timeZone)
        var weeks: [HeatmapWeek] = []
        var currentCells: [HeatmapCell] = []
        var weekIndex = 0
        var lastMonth = -1

        func flushWeek() {
            guard !currentCells.isEmpty else { return }
            // Label a week with the month that starts inside it (GitHub-style:
            // the label sits above the first column containing day 1).
            var label: String?
            for cell in currentCells {
                guard case .day(let day) = cell,
                      let date = InsightsFormatting.date(forDay: day.day, timeZone: timeZone) else { continue }
                let month = calendar.component(.month, from: date)
                if month != lastMonth {
                    label = Self.monthFormatter.string(from: date)
                    lastMonth = month
                    break
                }
            }
            weeks.append(HeatmapWeek(id: weekIndex, monthLabel: label, cells: currentCells))
            weekIndex += 1
            currentCells = []
        }

        for day in days {
            guard let date = InsightsFormatting.date(forDay: day.day, timeZone: timeZone) else { continue }
            let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
            if currentCells.isEmpty, weekday > 1 {
                for pad in 1..<weekday {
                    currentCells.append(.padding(id: "pad-\(day.day)-\(pad)"))
                }
            }
            if calendar.component(.weekday, from: date) == 1, !currentCells.isEmpty {
                flushWeek()
            }
            currentCells.append(.day(day))
        }
        flushWeek()
        self.weeks = weeks
    }

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM"
        return formatter
    }()
}
