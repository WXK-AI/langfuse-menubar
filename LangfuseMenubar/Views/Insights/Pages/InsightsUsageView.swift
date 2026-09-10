import SwiftUI

/// Usage page: the synchronized trend plus tool/provider/model/project
/// attribution tables. Breakdowns come straight from the snapshot; unknown
/// attribution is a designed empty state, never invented rows.
struct InsightsUsageView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                UsageTrendChart(viewModel: viewModel)

                if viewModel.breakdowns.isEmpty {
                    InsightsEmptyState(
                        systemImage: "chart.bar",
                        title: "No breakdowns",
                        message: "The selected sources do not report usage attribution for this query."
                    )
                } else {
                    ForEach(viewModel.breakdowns) { breakdown in
                        BreakdownTable(
                            breakdown: breakdown,
                            shareTotal: viewModel.breakdownShareTotal(breakdown)
                        )
                    }
                }
            }
            .padding(16)
        }
    }
}
