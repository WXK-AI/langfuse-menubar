import SwiftUI

/// Usage page: the synchronized trend on top, then tool/model/project
/// attribution in a dense two-column grid so the whole picture fits without
/// scrolling at the default size. A "Top models" detail card surfaces the
/// per-model token shape (input / output / cache) reported by the
/// instrumentation source. Unavailable attribution is a designed empty state,
/// never invented rows.
struct InsightsUsageView: View {
    @ObservedObject var viewModel: InsightsViewModel
    /// Langfuse app model, injected for the per-model token detail. Optional
    /// so the window also works without a configured Langfuse connection.
    @EnvironmentObject private var appModel: AppModel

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

            TopModelsDetailCard(models: appModel.snapshot.metrics.topModels, formatCost: appModel.formatModelCost)
        }
    }
}

/// Per-model token shape from the instrumentation source: cost plus the
/// input / output / cache-read / cache-creation split and the derived
/// cache-hit rate. Renders nothing when no models are reported.
struct TopModelsDetailCard: View {
    let models: [ModelCost]
    let formatCost: (Double) -> String

    var body: some View {
        if !models.isEmpty {
            InsightsPanel {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Top models by cost")
                            .font(.callout.weight(.semibold))
                        InsightsTag(text: "Instrumentation", systemImage: "waveform.path.ecg", tint: .blue)
                        Spacer()
                        Text("input / output / cache")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    columnHeader

                    ForEach(Array(models.enumerated()), id: \.element.id) { index, item in
                        modelRow(index: index, item: item)
                    }

                    Text("Token shape from the instrumentation source (e.g. Langfuse). Cache-hit rate is cache reads over total input-side tokens; attribution is never added to totals.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var columnHeader: some View {
        HStack(spacing: 8) {
            Text("Model")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Input")
                .frame(width: 64, alignment: .trailing)
            Text("Output")
                .frame(width: 64, alignment: .trailing)
            Text("Cache hit")
                .frame(width: 62, alignment: .trailing)
            Text("Cost")
                .frame(width: 60, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }

    private func modelRow(index: Int, item: ModelCost) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text("\(index + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                TruncatedLabel(text: item.name.isEmpty ? "Unnamed model" : item.name, font: .callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(tokenText(item.inputTokens))
                .font(InsightsTheme.monoCaption)
                .frame(width: 64, alignment: .trailing)
            Text(tokenText(item.outputTokens))
                .font(InsightsTheme.monoCaption)
                .frame(width: 64, alignment: .trailing)
            cacheText(item)
                .frame(width: 62, alignment: .trailing)
            Text(formatCost(item.cost))
                .font(InsightsTheme.monoCaption.weight(.semibold))
                .frame(width: 60, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibility(index: index, item: item))
    }

    private func tokenText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return InsightsFormatting.abbreviated(value)
    }

    @ViewBuilder
    private func cacheText(_ item: ModelCost) -> some View {
        if let hit = item.cacheHitRate {
            Text(InsightsFormatting.percentString(hit * 100))
                .font(InsightsTheme.monoCaption)
                .foregroundStyle(hit >= 0.5 ? InsightsTheme.accent : .primary)
                .help(cacheTooltip(item))
        } else {
            Text("—")
                .font(InsightsTheme.monoCaption)
                .foregroundStyle(.tertiary)
        }
    }

    private func cacheTooltip(_ item: ModelCost) -> String {
        var parts: [String] = []
        if let reads = item.cacheReadTokens {
            parts.append("cache reads \(InsightsFormatting.grouped(reads))")
        }
        if let creations = item.cacheCreationTokens {
            parts.append("cache creations \(InsightsFormatting.grouped(creations))")
        }
        return parts.joined(separator: " · ")
    }

    private func rowAccessibility(index: Int, item: ModelCost) -> String {
        let name = item.name.isEmpty ? "Unnamed model" : item.name
        var label = "\(index + 1). \(name), cost \(formatCost(item.cost))"
        if let input = item.inputTokens {
            label += ", input \(InsightsFormatting.grouped(input)) tokens"
        }
        if let output = item.outputTokens {
            label += ", output \(InsightsFormatting.grouped(output)) tokens"
        }
        if let hit = item.cacheHitRate {
            label += ", cache hit rate \(InsightsFormatting.percentString(hit * 100))"
        }
        return label
    }
}
