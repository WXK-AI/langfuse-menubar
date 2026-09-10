import SwiftUI

/// Overview: four backend-computed cards, the contribution heatmap as the
/// dominant visual, the synchronized daily trend, a selected-day detail
/// panel, and evidence-based observations.
struct InsightsOverviewView: View {
    @ObservedObject var viewModel: InsightsViewModel

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if viewModel.snapshot == nil, !viewModel.isLoading {
                    InsightsEmptyState(
                        systemImage: "tray",
                        title: "No snapshot loaded",
                        message: "Load a snapshot to see usage. Demo datasets are labeled; live values arrive from the backend provider."
                    )
                } else {
                    cardRow
                    if let notice = viewModel.coverageNotice {
                        InsightsNoticeRow(
                            icon: "info.circle",
                            text: notice,
                            role: .info,
                            actionTitle: nil,
                            action: nil
                        )
                    }
                    ContributionHeatmap(viewModel: viewModel)
                    HStack(alignment: .top, spacing: 12) {
                        UsageTrendChart(viewModel: viewModel)
                        SelectedDayPanel(viewModel: viewModel)
                            .frame(width: 260)
                    }
                    if !viewModel.insights.isEmpty {
                        insightsSection
                    }
                }
            }
            .padding(16)
        }
    }

    private var cardRow: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(viewModel.summaryCards) { card in
                SummaryCard(card: card)
            }
        }
    }

    private var insightsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Observations")
                .font(.callout.weight(.semibold))
            ForEach(viewModel.insights) { insight in
                InsightsNoticeRow(
                    icon: insight.basis == .observed ? "eye" : "function",
                    text: "\(insight.title) — \(insight.detail)",
                    role: .info,
                    actionTitle: nil,
                    action: nil
                )
                .accessibilityHint(insight.basis == .observed ? "Observed from recorded data" : "Estimated")
            }
        }
    }
}

/// Detail panel for the selected heatmap day: exact value, unit, coverage,
/// and contributing sources. Restores the period view via Clear.
struct SelectedDayPanel: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsCard {
            if let selected = viewModel.selectedDaySummary {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Day details")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        Button("Clear") { viewModel.clearDaySelection() }
                            .controlSize(.small)
                            .accessibilityLabel("Clear day selection")
                    }

                    Text(selected.fullDate)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let value = selected.day.value {
                        Text(InsightsFormatting.grouped(value))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text(InsightsFormatting.unitNoun(viewModel.heatmapUnit, value: value))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("No recorded history")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text("Unknown is not zero.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 6) {
                        InsightsTag(
                            text: InsightsFormatting.coverageLabel(selected.day.coverage),
                            systemImage: selected.day.coverage == .complete ? "checkmark.circle" : "circle.lefthalf.filled",
                            tint: selected.day.coverage == .complete ? .green : .orange
                        )
                    }

                    let contributors = viewModel.contributorNames(for: selected.day)
                    if !contributors.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Contributing sources")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            ForEach(contributors, id: \.self) { name in
                                TruncatedLabel(text: name, font: .caption)
                            }
                        }
                    }

                    if let notice = viewModel.selectionCoverageNotice {
                        Text(notice)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Day details")
                        .font(.callout.weight(.semibold))
                    Text("Select a day in the heatmap to see its exact value, coverage, and contributing sources.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
