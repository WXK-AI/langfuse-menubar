import SwiftUI

/// Insights window root: compact native sidebar + page content, with the
/// shared header (period, metric, source filter, freshness, refresh) above
/// every page so filter context is always visible.
struct InsightsRootView: View {
    @StateObject var viewModel: InsightsViewModel

    var body: some View {
        NavigationSplitView {
            InsightsSidebar(selection: $viewModel.selectedPage, isDemo: viewModel.isDemo)
                .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 210)
        } detail: {
            VStack(spacing: 0) {
                InsightsHeader(viewModel: viewModel)
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("Usage Insights")
        }
        .task {
            await viewModel.loadInitial()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.selectedPage {
        case .overview:
            InsightsOverviewView(viewModel: viewModel)
        case .usage:
            InsightsUsageView(viewModel: viewModel)
        case .accounts:
            InsightsAccountsView(viewModel: viewModel)
        case .connections:
            InsightsConnectionsView(viewModel: viewModel)
        }
    }
}

struct InsightsSidebar: View {
    @Binding var selection: InsightsPage
    let isDemo: Bool

    var body: some View {
        List(InsightsPage.allCases, selection: $selection) { page in
            Label(page.rawValue, systemImage: page.systemImage)
                .tag(page)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if isDemo {
                HStack(spacing: 6) {
                    Image(systemName: "theatermasks.fill")
                        .accessibilityHidden(true)
                    Text("Demo data — fictional values")
                        .font(.caption)
                }
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Demo mode: all values are fictional")
            }
        }
    }
}
