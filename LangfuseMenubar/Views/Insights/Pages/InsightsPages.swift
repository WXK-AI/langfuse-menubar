import SwiftUI

/// Page placeholders — each is replaced by its real implementation in the
/// feature commits that follow; the shell commit keeps navigation complete.

struct InsightsOverviewView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InsightsEmptyState(
                    systemImage: "square.grid.2x2",
                    title: "Overview",
                    message: "Summary cards and the contribution heatmap land here."
                )
            }
            .padding(16)
        }
    }
}

struct InsightsUsageView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InsightsEmptyState(
                    systemImage: "chart.bar.xaxis",
                    title: "Usage",
                    message: "Trend and tool/model/project breakdowns land here."
                )
            }
            .padding(16)
        }
    }
}

struct InsightsAccountsView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InsightsEmptyState(
                    systemImage: "gauge.with.dots.needle.67percent",
                    title: "Accounts & Limits",
                    message: "Provider-reported quota windows land here."
                )
            }
            .padding(16)
        }
    }
}

struct InsightsConnectionsView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InsightsEmptyState(
                    systemImage: "point.3.connected.trianglepath.dotted",
                    title: "Connections",
                    message: "Source states and recovery guidance land here."
                )
            }
            .padding(16)
        }
    }
}
