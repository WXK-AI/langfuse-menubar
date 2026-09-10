import SwiftUI

/// Card container used across the window — grouped background, one radius,
/// subtle border in increased contrast.
struct InsightsPanel<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: InsightsTheme.cardRadius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: InsightsTheme.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(reduceTransparency ? 0.30 : 0.07), lineWidth: 1)
            )
            .shadow(color: .black.opacity(reduceTransparency ? 0 : 0.05), radius: 6, y: 2)
    }
}

/// Small tinted pill for coverage/basis labels. Icon + text: state is never
/// carried by color alone.
struct InsightsTag: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 8, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.medium))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(tint)
        .background(
            Capsule().fill(tint.opacity(0.12))
        )
        .accessibilityElement(children: .combine)
    }
}

/// Designed empty/unavailable state. Never a bare zero.
struct InsightsEmptyState: View {
    let systemImage: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout.weight(.medium))
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
    }
}

/// Connection/source state chip with icon + label.
struct ConnectionStateView: View {
    let state: InsightsPreviewSourceState

    var body: some View {
        InsightsTag(text: label, systemImage: icon, tint: InsightsTheme.stateColor(state))
    }

    private var label: String {
        switch state {
        case .connected: return "Connected"
        case .collecting: return "Collecting"
        case .stale: return "Stale"
        case .offline: return "Offline"
        case .authRequired: return "Sign in required"
        case .unsupported: return "Unsupported"
        case .disconnected: return "Disconnected"
        }
    }

    private var icon: String {
        switch state {
        case .connected: return "checkmark.circle.fill"
        case .collecting: return "arrow.triangle.2.circlepath"
        case .stale: return "clock.exclamationmark"
        case .offline: return "wifi.slash"
        case .authRequired: return "person.crop.circle.badge.exclamationmark"
        case .unsupported: return "questionmark.circle"
        case .disconnected: return "cable.connector.slash"
        }
    }
}

/// Quota account state chip — the state vocabulary differs from sources.
struct QuotaStateTag: View {
    let state: InsightsPreviewQuotaState
    /// An elapsed reset awaiting a fresh observation is called out explicitly.
    var unconfirmedReset: Bool = false

    var body: some View {
        if unconfirmedReset {
            InsightsTag(text: "Reset unconfirmed", systemImage: "arrow.clockwise.circle", tint: .orange)
        } else {
            InsightsTag(text: label, systemImage: icon, tint: InsightsTheme.quotaStateColor(state))
        }
    }

    private var label: String {
        switch state {
        case .available: return "Available"
        case .stale: return "Stale"
        case .unavailable: return "Unavailable"
        case .rateLimited: return "Rate limited"
        case .authRequired: return "Sign in required"
        case .disconnected: return "Disconnected"
        }
    }

    private var icon: String {
        switch state {
        case .available: return "checkmark.circle.fill"
        case .stale: return "clock.exclamationmark"
        case .unavailable: return "minus.circle"
        case .rateLimited: return "hand.raised.fill"
        case .authRequired: return "person.crop.circle.badge.exclamationmark"
        case .disconnected: return "cable.connector.slash"
        }
    }
}

/// Notice banner with an accessible action. Children stay accessible — the
/// row never hides its button from VoiceOver.
struct InsightsNoticeRow: View {
    enum Role {
        case info, warning, critical

        var tint: Color {
            switch self {
            case .info: return .blue
            case .warning: return .orange
            case .critical: return .red
            }
        }
    }

    let icon: String
    let text: String
    var role: Role = .info
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(role.tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(role.tint.opacity(0.10))
        )
        .accessibilityElement(children: .contain)
    }
}

/// Truncating label whose full text remains available to tooltip + VoiceOver.
struct TruncatedLabel: View {
    let text: String
    var font: Font = .callout

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text)
            .accessibilityLabel(text)
    }
}
