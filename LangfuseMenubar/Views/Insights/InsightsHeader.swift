import SwiftUI

/// Shared header: page title, reporting period, metric, source filter,
/// freshness, and refresh. Present on every page so the active query stays
/// visible; filters distinguish sources (harness/provider/account mapping is
/// resolved by the backend into `query.sourceIds`).
struct InsightsHeader: View {
    @ObservedObject var viewModel: InsightsViewModel
    @State private var showingSourceFilter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: title + freshness + refresh
            HStack(alignment: .center, spacing: 8) {
                Text(viewModel.selectedPage.rawValue)
                    .font(.title3.weight(.semibold))

                if viewModel.isDemo {
                    InsightsTag(text: "Demo", systemImage: "theatermasks.fill", tint: .orange)
                        .accessibilityLabel("Demo data")
                }

                Spacer(minLength: 8)

                lastUpdate
                refreshButton
            }

            // Row 2: query controls
            HStack(alignment: .center, spacing: 10) {
                Picker(selection: $viewModel.period) {
                    ForEach(InsightsPeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)
                .frame(width: 250)
                .accessibilityLabel("Reporting period")

                Menu {
                    Picker("Metric", selection: $viewModel.metric) {
                        ForEach(InsightsDisplayMetric.allCases) { metric in
                            let supported = viewModel.availableMetrics.contains(metric)
                            Text(metric.title)
                                .tag(metric)
                                .selectionDisabled(!supported)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 4) {
                        Text(viewModel.metric.title)
                            .font(.callout)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Usage metric: \(viewModel.metric.title)")
                .help(metricHelp)

                sourceFilterButton

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var lastUpdate: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            Label(viewModel.lastUpdateText, systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Last update: \(viewModel.lastUpdateText)")
    }

    private var refreshButton: some View {
        Button {
            viewModel.refresh()
        } label: {
            if viewModel.isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(viewModel.isLoading)
        .help("Refresh (⌘R). Refresh honors each source's eligibility; a rate-limited source refreshes when allowed.")
        .accessibilityLabel("Refresh")
    }

    private var sourceFilterButton: some View {
        Button {
            showingSourceFilter.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                Text(sourceFilterTitle)
                    .lineLimit(1)
            }
        }
        .popover(isPresented: $showingSourceFilter, arrowEdge: .bottom) {
            SourceFilterPopover(viewModel: viewModel)
        }
        .accessibilityLabel("Source filter: \(sourceFilterTitle)")
    }

    private var sourceFilterTitle: String {
        if viewModel.allSourcesSelected {
            return viewModel.sources.isEmpty ? "No sources" : "All sources"
        }
        let count = viewModel.selectedSourceIDs?.count ?? 0
        return count == 0 ? "No sources selected" : "\(count) of \(viewModel.sources.count) sources"
    }

    private var metricHelp: String {
        if viewModel.availableMetrics.isEmpty {
            return "No selected source reports a usage metric."
        }
        let unavailable = InsightsDisplayMetric.allCases.filter { !viewModel.availableMetrics.contains($0) }
        if unavailable.isEmpty {
            return "All metrics are supported by the selected sources."
        }
        let names = unavailable.map(\.title).joined(separator: ", ")
        return "Only metrics the selected sources support are selectable. Not reported: \(names)."
    }
}

/// Multi-select source filter. Sources keep harness/provider/account identity
/// visible so a Langfuse observation source is never confused with the
/// harness or the account it observes.
struct SourceFilterPopover: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sources")
                    .font(.headline)
                Spacer()
                Button("All") { viewModel.selectAllSources() }
                    .controlSize(.small)
                    .disabled(viewModel.allSourcesSelected)
            }

            if viewModel.sources.isEmpty {
                Text("No sources in this snapshot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.sources) { source in
                    Toggle(isOn: binding(for: source)) {
                        VStack(alignment: .leading, spacing: 2) {
                            TruncatedLabel(text: source.displayName)
                            Text(identityLine(for: source))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("\(source.displayName), \(identityLine(for: source))")
                }
            }

            Text("Filtering re-queries the same sources; unknown history is never counted as zero.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 300)
    }

    private func binding(for source: InsightsPreviewSource) -> Binding<Bool> {
        Binding(
            get: { viewModel.isSourceSelected(source) },
            set: { _ in viewModel.toggleSource(source) }
        )
    }

    private func identityLine(for source: InsightsPreviewSource) -> String {
        var parts: [String] = []
        if let harness = source.harnessId { parts.append(harness) }
        if let provider = source.providerId { parts.append(provider) }
        if parts.isEmpty { parts.append("Instrumentation source") }
        return parts.joined(separator: " · ")
    }
}
