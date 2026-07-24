import SwiftUI

struct MenuBarLabelView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .imageScale(.medium)
                .accessibilityHidden(true)
            if model.menuBarMetric != .icon {
                Text(model.menuBarTitle)
                    .font(.system(.body, design: .rounded).monospacedDigit())
                    .opacity(model.isStale ? 0.55 : 1.0)
            }
            if model.hasAnyThresholdWarning {
                // Non-color-only: triangle glyph (and "!" fallback sense via SF Symbol name).
                Image(systemName: "exclamationmark.triangle.fill")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .onAppear {
            model.onAppear()
        }
    }

    private var accessibilityText: String {
        var parts: [String] = ["Langfuse"]
        switch model.menuBarMetric {
        case .cost:
            parts.append("today's cost \(model.costDisplay)")
        case .tokens:
            parts.append("today's tokens \(model.tokensDisplay)")
        case .observations:
            parts.append("observations \(model.observationsDisplay)")
        case .icon:
            break
        }
        switch model.status {
        case .offline:
            parts.append("offline")
        case .rateLimited:
            parts.append("rate limited")
        case .error:
            parts.append("error")
        case .loading:
            parts.append("refreshing")
        case .idle, .ok:
            break
        }
        if model.isStale {
            parts.append("stale")
        }
        if model.hasAnyThresholdWarning {
            parts.append("above threshold")
        }
        return parts.joined(separator: ", ")
    }
}
