import SwiftUI

struct PopoverView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            metrics
            Divider()
            actions
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            if !model.hasCompletedOnboarding {
                openSettings()
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.connection.displayName)
                    .font(.headline)
                Spacer()
                statusBadge
            }
            if model.isStale {
                Text("Showing last successful data (stale)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let caption = model.rateLimitCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if case .error(let message) = model.status, !model.isStale || model.snapshot.refreshedAt == .distantPast {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch model.status {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Refreshing")
        case .ok:
            Label("OK", systemImage: "checkmark.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
                .accessibilityLabel("Connected")
        case .error:
            Label("Error", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.orange)
                .accessibilityLabel("Error")
        case .rateLimited:
            Label("Rate limited", systemImage: "clock.badge.exclamationmark")
                .labelStyle(.iconOnly)
                .foregroundStyle(.orange)
                .accessibilityLabel("Rate limited")
        case .idle:
            Label("Idle", systemImage: "circle")
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Idle")
        }
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 8) {
            metricRow(title: "Today's cost", value: model.costDisplay, emphasized: true)
            metricRow(title: "Tokens", value: model.tokensDisplay, emphasized: false)
            metricRow(title: "Observations", value: model.observationsDisplay, emphasized: false)
            metricRow(title: "Avg latency", value: model.avgLatencyDisplay, emphasized: false)
            metricRow(title: "P95 latency", value: model.p95LatencyDisplay, emphasized: false)
            metricRow(
                title: "Errors",
                value: model.errorCountDisplay,
                emphasized: false,
                valueColor: model.hasErrors ? Color.red : nil
            )

            if !model.snapshot.metrics.topModels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Top models")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(model.snapshot.metrics.topModels.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 6) {
                            Text("\(index + 1).")
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)
                            Text(item.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Formatters.formatCost(item.cost))
                                .font(.body.monospacedDigit())
                        }
                        .accessibilityLabel("Model \(index + 1): \(item.name), \(Formatters.formatCost(item.cost))")
                    }
                }
                .padding(.top, 2)
            }

            metricRow(title: "Last refresh", value: model.lastRefreshDisplay, emphasized: false)
        }
    }

    private func metricRow(
        title: String,
        value: String,
        emphasized: Bool,
        valueColor: Color? = nil
    ) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(emphasized ? .title3.weight(.semibold).monospacedDigit() : .body.monospacedDigit())
                .foregroundStyle(valueColor ?? Color.primary)
                .accessibilityLabel("\(title): \(value)")
        }
    }

    private var actions: some View {
        VStack(spacing: 6) {
            Button {
                model.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled({
                if case .loading = model.status { return true }
                // Manual refresh is allowed while rate-limited (may extend pause if still 429).
                return false
            }())
            .keyboardShortcut("r", modifiers: .command)

            Button {
                model.openLangfuseInBrowser()
            } label: {
                Label("Open Langfuse", systemImage: "safari")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            HStack(spacing: 8) {
                Button("Settings…") {
                    model.prepareSettingsForm()
                    openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)

                Spacer()

                Button("Quit") {
                    model.quit()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
    }
}
