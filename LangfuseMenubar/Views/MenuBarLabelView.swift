import SwiftUI

struct MenuBarLabelView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "chart.bar.doc.horizontal")
                .imageScale(.medium)
                .accessibilityHidden(true)
            if model.menuBarMetric != .icon {
                Text(model.menuBarTitle)
                    .font(.system(.body, design: .rounded).monospacedDigit())
                    .opacity(model.isStale ? 0.55 : 1.0)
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
        if model.isStale {
            parts.append("stale")
        }
        return parts.joined(separator: ", ")
    }
}
