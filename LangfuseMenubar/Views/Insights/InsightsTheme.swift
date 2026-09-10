import SwiftUI

/// Modern design language for Usage Insights: a warm coral accent ramp
/// ([CC]-usage heatmap feel), translucent material surfaces, consistent
/// radii, and mono/rounded type with tabular numerals throughout.
enum InsightsTheme {

    // MARK: - Accent ramp (heatmap + trend + bars)

    /// Warm coral/orange accent — the heatmap's signature color.
    static let accent = Color(red: 0.93, green: 0.46, blue: 0.30)
    static let accentDeep = Color(red: 0.80, green: 0.32, blue: 0.18)

    /// Heatmap intensity for a measured value on a stable 0…1 scale.
    /// Level 0 is a *measured zero* — a faint neutral fill, never confused
    /// with unknown history.
    static func heatmapFill(fraction: Double) -> Color {
        guard fraction > 0 else {
            // Measured zero: barely-there neutral, distinct from unknown.
            return Color.primary.opacity(0.06)
        }
        switch fraction {
        case ..<0.2: return accent.opacity(0.22)
        case ..<0.4: return accent.opacity(0.42)
        case ..<0.6: return accent.opacity(0.62)
        case ..<0.8: return accent.opacity(0.82)
        default: return accentDeep
        }
    }

    /// Unknown history: dashed outline over clear fill so it can never read
    /// as inactivity. Non-color cue (outline) as well as tone.
    static let unknownFill = Color.clear
    static let unknownStroke = Color.primary.opacity(0.28)

    static let futureFill = Color.primary.opacity(0.03)

    // MARK: - Semantic state colors

    static func stateColor(_ state: InsightsPreviewSourceState) -> Color {
        switch state {
        case .connected: return .green
        case .collecting: return .blue
        case .stale: return .orange
        case .offline: return .gray
        case .authRequired: return .orange
        case .unsupported: return .gray
        case .disconnected: return .gray
        }
    }

    static func quotaStateColor(_ state: InsightsPreviewQuotaState) -> Color {
        switch state {
        case .available: return .green
        case .stale: return .orange
        case .unavailable: return .gray
        case .rateLimited: return .orange
        case .authRequired: return .orange
        case .disconnected: return .gray
        }
    }

    /// Quota bar tint follows severity; the textual percentage is always
    /// present so severity is never carried by color alone.
    static func quotaBarColor(usedPercent: Double?) -> Color {
        guard let usedPercent else { return Color.primary.opacity(0.25) }
        switch usedPercent {
        case ..<60: return accent
        case ..<85: return .orange
        default: return .red
        }
    }

    // MARK: - Shape

    static let cardRadius: CGFloat = 14
    static let innerRadius: CGFloat = 9
    static let cellRadius: CGFloat = 3.5
    static let cellSpacing: CGFloat = 3
    static let cellSize: CGFloat = 12
    /// Compact cells for the menu-bar popover heatmap.
    static let popoverCellSize: CGFloat = 9
    static let popoverCellRadius: CGFloat = 2.5

    // MARK: - Type

    /// Big card numbers: rounded, friendly, mono digits for stable width.
    static let cardValueFont = Font.system(.title2, design: .rounded).weight(.semibold)
    /// Dense numeric metadata: monospaced, tabular — the [CC] usage feel.
    static let monoCaption = Font.caption.monospacedDigit()
    static let monoBody = Font.callout.monospacedDigit()
    /// Compact mono for popover figures.
    static let monoCompact = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let monoCompactSmall = Font.system(size: 10, weight: .regular, design: .monospaced)
}
