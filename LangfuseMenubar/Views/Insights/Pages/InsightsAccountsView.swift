import SwiftUI

/// Accounts & Limits: one card per provider/account bucket, sorted by closest
/// to limit. Account quotas stay separate from activity and from each other —
/// there is deliberately no combined "subscription remaining" number.
struct InsightsAccountsView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InsightsNoticeRow(
                    icon: "info.circle",
                    text: "Each account's limits are reported independently by its provider. Token activity never substitutes for a quota, and percentages are never combined across accounts.",
                    role: .info,
                    actionTitle: nil,
                    action: nil
                )

                if viewModel.quotaAccounts.isEmpty {
                    InsightsEmptyState(
                        systemImage: "gauge.with.dots.needle.0percent",
                        title: "No accounts report limits",
                        message: "Connect a source with quota support to see provider-reported windows here."
                    )
                } else {
                    Picker("Sort", selection: $viewModel.quotaSort) {
                        ForEach(QuotaSort.allCases) { sort in
                            Text(sort.rawValue).tag(sort)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                    .accessibilityLabel("Sort accounts")

                    ForEach(viewModel.quotaAccounts) { account in
                        QuotaAccountCard(viewModel: viewModel, account: account)
                    }
                }
            }
            .padding(16)
        }
    }
}
