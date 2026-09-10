import SwiftUI

/// One overview measure. Driven entirely by the backend card: unsupported
/// values arrive null and render an honest unavailable/partial state — never
/// a fabricated zero.
struct SummaryCard: View {
    let card: InsightsPreviewCard

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Text(card.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if card.measure.coverage == .partial {
                        InsightsTag(text: "Partial", systemImage: "circle.lefthalf.filled", tint: .orange)
                    }
                }

                if let value = card.measure.value {
                    Text(InsightsFormatting.displayValue(value: value, unit: card.measure.unit))
                        .font(InsightsTheme.cardValueFont)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Text("Unavailable")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.tertiary)
                }

                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
        }
    }

    /// The basis stays visible — an API-equivalent estimate is never rendered
    /// as money actually spent.
    private var subtitle: String {
        var parts: [String] = []
        if card.measure.value != nil {
            parts.append(InsightsFormatting.basisLabel(card.measure.basis))
            if let exact = InsightsFormatting.exactValue(card.measure),
               exact != InsightsFormatting.displayValue(value: card.measure.value, unit: card.measure.unit) {
                parts.append(exact)
            }
        } else {
            parts.append("Not reported by the selected sources")
        }
        if let detail = card.detail {
            parts.append(detail)
        }
        return parts.joined(separator: " · ")
    }

    private var accessibilityText: String {
        var text = card.title + ": "
        if let exact = InsightsFormatting.exactValue(card.measure) {
            text += "\(exact) \(InsightsFormatting.unitNoun(card.measure.unit, value: card.measure.value))"
            text += ", \(InsightsFormatting.basisLabel(card.measure.basis))"
        } else {
            text += "unavailable"
        }
        if card.measure.coverage == .partial {
            text += ", partial coverage"
        }
        return text
    }
}
