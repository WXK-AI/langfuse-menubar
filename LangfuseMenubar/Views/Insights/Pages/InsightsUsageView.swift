import SwiftUI

/// Usage page: the synchronized trend on top, then tool/model/project
/// attribution in a dense two-column grid so the whole picture fits without
/// scrolling at the default size. Unavailable attribution is a designed
/// empty state, never invented rows.
struct InsightsUsageView: View {
    @ObservedObject var viewModel: InsightsViewModel

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 640 || proxy.size.width < 980
            Group {
                if compact {
                    ScrollView { content }
                } else {
                    content
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            UsageTrendChart(viewModel: viewModel, chartHeight: 110)

            if viewModel.breakdowns.isEmpty {
                InsightsEmptyState(
                    systemImage: "chart.bar",
                    title: "No breakdowns",
                    message: "The selected sources do not report usage attribution for this query."
                )
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(viewModel.breakdowns) { breakdown in
                        BreakdownTable(
                            breakdown: breakdown,
                            shareTotal: viewModel.breakdownShareTotal(breakdown)
                        )
                    }
                }
            }
        }
    }
}
