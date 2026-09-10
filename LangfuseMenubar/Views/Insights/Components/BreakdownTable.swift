import SwiftUI

/// Attribution table for one breakdown dimension (tool / provider / model /
/// project). Rows are attribution of the same usage — they are never added
/// to the headline totals. Unavailable attribution renders a designed empty
/// state rather than invented allocations.
struct BreakdownTable: View {
    let breakdown: InsightsPreviewBreakdown
    /// Total used for share fractions (sum of known rows only).
    let shareTotal: Double
    /// Display cap; the remainder collapses into a footnote, not a fake row.
    var rowLimit: Int = 8

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(breakdown.title)
                        .font(.callout.weight(.semibold))
                    if breakdown.coverage == .partial {
                        InsightsTag(text: "Partial", systemImage: "circle.lefthalf.filled", tint: .orange)
                    }
                    Spacer()
                }

                if breakdown.coverage == .unavailable || breakdown.rows.isEmpty {
                    InsightsEmptyState(
                        systemImage: "tablecells",
                        title: "Attribution unavailable",
                        message: emptyMessage
                    )
                } else {
                    columnHeader
                    ForEach(Array(visibleRows.enumerated()), id: \.element.id) { index, row in
                        BreakdownRowView(
                            row: row,
                            rank: index + 1,
                            share: share(for: row),
                            unit: breakdown.unit
                        )
                    }
                    if breakdown.rows.count > rowLimit {
                        Text("+ \(breakdown.rows.count - rowLimit) more not shown")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text("Attribution of the period total — not additional usage.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var visibleRows: [InsightsPreviewBreakdownRow] {
        Array(breakdown.rows.prefix(rowLimit))
    }

    private var emptyMessage: String {
        switch breakdown.id {
        case "models":
            return "No selected source reports model attribution for this period. Usage totals remain valid; the split is unknown."
        case "projects":
            return "No selected source reports project attribution for this period. Usage totals remain valid; the split is unknown."
        default:
            return "The selected sources do not report this breakdown for the current query."
        }
    }

    private func share(for row: InsightsPreviewBreakdownRow) -> Double? {
        guard let value = row.value, shareTotal > 0 else { return nil }
        return value / shareTotal
    }

    private var columnHeader: some View {
        HStack {
            Text("Name")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Share")
                .frame(width: 52, alignment: .trailing)
            Text(InsightsFormatting.unitNoun(breakdown.unit).capitalized)
                .frame(width: 76, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
}

private struct BreakdownRowView: View {
    let row: InsightsPreviewBreakdownRow
    let rank: Int
    let share: Double?
    let unit: InsightsPreviewUnit

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                TruncatedLabel(text: row.name, font: .callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let share {
                    Text(InsightsFormatting.percentString(share * 100))
                        .font(InsightsTheme.monoCaption)
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                } else {
                    Text("—")
                        .font(InsightsTheme.monoCaption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 52, alignment: .trailing)
                }
                Text(row.value.map { InsightsFormatting.axisValue($0, unit: unit) } ?? "—")
                    .font(InsightsTheme.monoCaption)
                    .frame(width: 76, alignment: .trailing)
                    .help(row.value.map { "\(InsightsFormatting.grouped($0)) \(InsightsFormatting.unitNoun(unit, value: $0))" } ?? "Unknown")
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                    if let share {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(InsightsTheme.accent.opacity(0.7))
                            .frame(width: max(2, proxy.size.width * min(max(share, 0), 1)))
                    }
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var text = "\(rank). \(row.name)"
        if let value = row.value {
            text += ", \(InsightsFormatting.grouped(value)) \(InsightsFormatting.unitNoun(unit, value: value))"
        } else {
            text += ", value unknown"
        }
        if let share {
            text += ", \(InsightsFormatting.percentString(share * 100)) of attributed usage"
        }
        return text
    }
}
