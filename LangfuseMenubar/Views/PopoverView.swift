import SwiftUI
import AppKit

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
                showSettings()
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
            if model.hasAnyThresholdWarning {
                Label("Above threshold", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Warning: one or more metrics are above threshold")
            }
            if model.isStale {
                Text("Showing last successful data (stale)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if case .offline = model.status {
                Text(ConnectionStatus.offline.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let caption = model.rateLimitCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let caption = model.compatibilityDegradedCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                .accessibilityLabel(ConnectionStatus.ok.label)
        case .error:
            Label("Error", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.orange)
                .accessibilityLabel("Error")
        case .offline:
            Label(ConnectionStatus.offline.label, systemImage: ConnectionStatus.offline.systemImage)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .accessibilityLabel(ConnectionStatus.offline.label)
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
        let warnings = model.thresholdWarnings
        return VStack(alignment: .leading, spacing: 8) {
            metricRow(
                title: "Today's cost",
                value: model.costDisplay,
                emphasized: true,
                isWarning: warnings.costBreached,
                warningLabel: "Cost above threshold"
            )
            metricRow(title: "Tokens", value: model.tokensDisplay, emphasized: false)
            metricRow(title: "Observations", value: model.observationsDisplay, emphasized: false)
            metricRow(title: "Avg latency", value: model.avgLatencyDisplay, emphasized: false)
            metricRow(
                title: "P95 latency",
                value: model.p95LatencyDisplay,
                emphasized: false,
                isWarning: warnings.p95Breached,
                warningLabel: "P95 latency above threshold"
            )
            metricRow(
                title: "Errors",
                value: model.errorCountDisplay,
                emphasized: false,
                valueColor: model.hasErrors ? Color.red : nil
            )
            metricRow(
                title: "Error rate",
                value: model.errorRateDisplay,
                emphasized: false,
                isWarning: warnings.errorRateBreached,
                warningLabel: "Error rate above threshold"
            )

            if !model.snapshot.metrics.sparkline.isEmpty {
                sparklineSection
            }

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
                            Text(model.formatModelCost(item.cost))
                                .font(.body.monospacedDigit())
                        }
                        .accessibilityLabel("Model \(index + 1): \(item.name), \(model.formatModelCost(item.cost))")
                    }
                }
                .padding(.top, 2)
            }

            metricRow(title: "Last activity", value: model.lastActivityDisplay, emphasized: false)
            metricRow(title: "Last refresh", value: model.lastRefreshDisplay, emphasized: false)
        }
    }

    /// Seven-day daily-cost bar chart. Hidden entirely when no sparkline data.
    private var sparklineSection: some View {
        let points = model.snapshot.metrics.sparkline
        let costs = points.map(\.cost)
        let maxCost = costs.compactMap { $0 }.max() ?? 0

        return VStack(alignment: .leading, spacing: 4) {
            Text("Last 7 days")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(points) { point in
                    let cost = point.cost ?? 0
                    let isToday = Calendar.current.isDateInToday(point.day)
                    let height: CGFloat = {
                        guard maxCost > 0, cost > 0 else { return 2 }
                        return max(4, CGFloat(cost / maxCost) * 24)
                    }()
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(isToday ? Color.accentColor : Color.secondary.opacity(0.55))
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                }
            }
            .frame(height: 26)
        }
        .padding(.top, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sparklineAccessibilityLabel(points: points))
    }

    private func sparklineAccessibilityLabel(points: [DailyCostPoint]) -> String {
        let values = points
            .map { Formatters.formatCost($0.cost, style: model.currencyDisplayStyle) }
            .joined(separator: ", ")
        return "Daily cost, last 7 days: \(values)"
    }

    private func metricRow(
        title: String,
        value: String,
        emphasized: Bool,
        valueColor: Color? = nil,
        isWarning: Bool = false,
        warningLabel: String = "Above threshold"
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if isWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .imageScale(.small)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Text(value)
                .font(emphasized ? .title3.weight(.semibold).monospacedDigit() : .body.monospacedDigit())
                .foregroundStyle(valueColor ?? Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            isWarning
                ? "\(title): \(value), \(warningLabel)"
                : "\(title): \(value)"
        )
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
                    showSettings()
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

    private func showSettings() {
        model.prepareSettingsForm()
        openSettings()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
