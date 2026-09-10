import SwiftUI

/// Connections: every source with its connection state, capabilities,
/// coverage window, and recovery guidance. Harness, provider, and account
/// identity stay separate — an instrumentation source (e.g. Langfuse) is
/// never presented as the harness it observes.
struct InsightsConnectionsView: View {
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if viewModel.sources.isEmpty {
                    InsightsEmptyState(
                        systemImage: "point.3.connected.trianglepath.dotted",
                        title: "No sources",
                        message: "Connect a harness, provider, or instrumentation source to begin collecting usage."
                    )
                } else {
                    ForEach(viewModel.sources) { source in
                        SourceConnectionCard(source: source, viewModel: viewModel)
                    }
                }
            }
            .padding(16)
        }
    }
}

private struct SourceConnectionCard: View {
    let source: InsightsPreviewSource
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        TruncatedLabel(text: source.displayName, font: .callout)
                            .fontWeight(.semibold)
                        identityLine
                    }
                    Spacer(minLength: 8)
                    ConnectionStateView(state: source.state)
                }

                if let note = source.coverageNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                capabilityRow
                metadataRows

                if let recovery = recoveryGuidance {
                    InsightsNoticeRow(
                        icon: recovery.icon,
                        text: recovery.text,
                        role: recovery.role,
                        actionTitle: nil,
                        action: nil
                    )
                }
            }
        }
    }

    private var identityLine: some View {
        HStack(spacing: 6) {
            if let harness = source.harnessId {
                Text(harness)
            }
            if let provider = source.providerId {
                Text("·")
                Text(provider)
            }
            if source.harnessId == nil && source.providerId == nil {
                Text("Instrumentation source")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var capabilityRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Capabilities")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if source.capabilities.isEmpty {
                Text("None reported")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text(source.capabilities.map(capabilityLabel).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var metadataRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let start = source.collectionStartDay {
                Text("History since \(InsightsFormatting.fullDay(start, timeZone: viewModel.reportingTimeZone))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("No history collected yet")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let last = source.lastSuccessAt,
               let freshness = InsightsFormatting.freshnessText(observedAt: last, now: viewModel.now) {
                Text("Last success: \(freshness)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if source.overlapPolicy != .primary {
                Text(overlapText)
                    .font(.caption2)
                    .foregroundStyle(source.overlapPolicy == .unresolved ? Color.orange : Color.secondary)
            }
        }
    }

    private var overlapText: String {
        switch source.overlapPolicy {
        case .supplemental:
            return "Supplemental source: enriches detail without raising combined totals."
        case .unresolved:
            return "Overlap unresolved: values enrich detail but stay out of combined totals until resolved."
        case .primary:
            return ""
        }
    }

    private func capabilityLabel(_ capability: InsightsPreviewCapability) -> String {
        switch capability {
        case .tokenHistory: return "Token history"
        case .requestHistory: return "Request history"
        case .turnHistory: return "Turn history"
        case .sessionHistory: return "Session history"
        case .modelBreakdown: return "Model breakdown"
        case .projectBreakdown: return "Project breakdown"
        case .quotaWindows: return "Quota windows"
        case .apiCost: return "API cost"
        }
    }

    /// Recovery guidance per state — concise, no wall of banners.
    private var recoveryGuidance: (icon: String, text: String, role: InsightsNoticeRow.Role)? {
        switch source.state {
        case .authRequired:
            return ("person.crop.circle.badge.exclamationmark",
                    "Sign in through the provider's own flow to resume. No credentials are read from other tools.",
                    .warning)
        case .unsupported:
            return ("questionmark.circle",
                    "This connector isn't supported by the installed version. History from other sources stays available; values are never fabricated.",
                    .info)
        case .disconnected:
            return ("cable.connector.slash",
                    "Disconnected. Connect to begin collecting; existing history from other sources is unaffected.",
                    .info)
        case .offline:
            return ("wifi.slash",
                    "Offline. Collection resumes when the network is available.",
                    .warning)
        case .stale:
            return ("clock.exclamationmark",
                    "The latest update didn't complete. Shown values are the last successful observation, not current usage.",
                    .warning)
        case .connected, .collecting:
            return nil
        }
    }
}
