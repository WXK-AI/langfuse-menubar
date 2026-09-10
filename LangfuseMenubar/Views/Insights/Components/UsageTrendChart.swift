import SwiftUI
import Charts

/// Daily trend synchronized with the active period, metric, and source
/// filters. Unknown days are gaps, never zero; the selected heatmap day is
/// marked and centers the visible window.
struct UsageTrendChart: View {
    @ObservedObject var viewModel: InsightsViewModel
    var chartHeight: CGFloat = 120

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Daily trend")
                        .font(.callout.weight(.semibold))
                    Text("· \(viewModel.metric.title.lowercased())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if viewModel.selectedDay != nil {
                        Text("Centered on selected day")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                if viewModel.visibleTrendDays.isEmpty {
                    InsightsEmptyState(
                        systemImage: "chart.xyaxis.line",
                        title: "No trend data",
                        message: "The selected sources do not report a daily series for this metric."
                    )
                } else {
                    chart
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(viewModel.visibleTrendDays, id: \.day) { day in
                if let date = InsightsFormatting.date(forDay: day.day, timeZone: viewModel.reportingTimeZone),
                   let value = day.value {
                    BarMark(
                        x: .value("Day", date, unit: .day),
                        y: .value(viewModel.metric.title, value)
                    )
                    .foregroundStyle(day.coverage == .partial
                                     ? InsightsTheme.accent.opacity(0.55)
                                     : InsightsTheme.accent)
                    .cornerRadius(2)
                }
            }
            if let selected = viewModel.selectedDay,
               let date = InsightsFormatting.date(forDay: selected, timeZone: viewModel.reportingTimeZone) {
                RuleMark(x: .value("Selected", date, unit: .day))
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(InsightsFormatting.axisValue(number, unit: viewModel.heatmapUnit))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: xStride)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                    .font(.caption2)
            }
        }
        .chartYScale(domain: 0...max(1, yMax))
        .frame(height: chartHeight)
        .accessibilityLabel(chartAccessibility)
    }

    private var yMax: Double {
        viewModel.visibleTrendDays.compactMap(\.value).max() ?? 1
    }

    private var xStride: Int {
        max(1, viewModel.visibleTrendDays.count / 8)
    }

    private var chartAccessibility: String {
        let known = viewModel.visibleTrendDays.compactMap(\.value)
        guard !known.isEmpty else {
            return "Daily trend: no recorded values in this period"
        }
        let total = known.reduce(0, +)
        let unknownCount = viewModel.visibleTrendDays.filter { $0.value == nil }.count
        var text = "Daily trend of \(viewModel.metric.title.lowercased()), \(viewModel.visibleTrendDays.count) days, total \(InsightsFormatting.grouped(total))"
        if unknownCount > 0 {
            text += ", \(unknownCount) days without recorded history"
        }
        return text
    }
}
