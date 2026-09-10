import SwiftUI

/// Accounts & Limits: a compact summary strip, then one card per
/// provider/account bucket in a responsive grid that fits the default window.
/// Each account's limits stay independent — never combined.
struct InsightsAccountsView: View {
    @ObservedObject var viewModel: InsightsViewModel

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 340), spacing: 10)]
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 620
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
            if viewModel.quotaAccounts.isEmpty {
                InsightsEmptyState(
                    systemImage: "gauge.with.dots.needle.0percent",
                    title: "No accounts report limits",
                    message: "Connect a source with quota support to see provider-reported windows here."
                )
            } else {
                summaryStrip

                Picker("Sort", selection: $viewModel.quotaSort) {
                    ForEach(QuotaSort.allCases) { sort in
                        Text(sort.rawValue).tag(sort)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)
                .accessibilityLabel("Sort accounts")

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(viewModel.quotaAccounts) { account in
                        QuotaAccountCard(viewModel: viewModel, account: account)
                    }
                }

                Text("Each account's limits are reported independently by its provider. Token activity never substitutes for a quota, and percentages are never combined across accounts.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// At-a-glance strip: how many accounts are near/over limit, and the
    /// single highest reported window.
    private var summaryStrip: some View {
        HStack(spacing: 10) {
            stripFigure(
                value: "\(viewModel.quotaAccounts.count)",
                label: "accounts"
            )
            stripFigure(
                value: "\(totalWindows)",
                label: "limit windows"
            )
            stripFigure(
                value: "\(nearLimitCount)",
                label: "near limit",
                tint: nearLimitCount > 0 ? .orange : .secondary
            )
            if let top = topWindow {
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(InsightsFormatting.percentString(top.used))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(InsightsTheme.quotaBarColor(usedPercent: top.used))
                    Text("highest: \(top.window.label)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
    }

    private func stripFigure(value: String, label: String, tint: Color = .primary) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(value) \(label)")
    }

    private var totalWindows: Int {
        viewModel.quotaAccounts.reduce(0) { $0 + $1.windows.count }
    }

    /// Accounts with any window at or above 85% used.
    private var nearLimitCount: Int {
        viewModel.quotaAccounts.filter { account in
            account.windows.contains { ($0.usedPercent ?? 0) >= 85 }
        }.count
    }

    private var topWindow: (window: InsightsPreviewQuotaWindow, used: Double)? {
        var best: (InsightsPreviewQuotaWindow, Double)?
        for account in viewModel.quotaAccounts {
            for window in account.windows {
                guard let used = window.usedPercent else { continue }
                if best == nil || used > best!.1 { best = (window, used) }
            }
        }
        return best
    }
}
