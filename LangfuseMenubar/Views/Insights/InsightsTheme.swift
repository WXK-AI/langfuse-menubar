import SwiftUI

/// Restrained graphite design language for the Insights window: one heatmap
/// accent ramp, semantic state colors, consistent radii, and tabular numerals.
/// Colors adapt to light/dark and increased contrast via system materials and
/// dynamic system colors.
enum InsightsTheme {

    // MARK: - Accent ramp (heatmap + trend)

    /// Single coherent accent (teal-green) used at five intensities.
    static let accent = Color(red: 0.16, green: 0.62, blue: 0.52)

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
        case ..<0.4: return accent.opacity(0.40)
        case ..<0.6: return accent.opacity(0.58)
        case ..<0.8: return accent.opacity(0.78)
        default: return accent
        }
    }

    /// Unknown history: hatched-look dashed stroke over clear fill so it can
    /// never read as inactivity. Non-color cue (outline) as well as tone.
    static let unknownFill = Color.clear
    static let unknownStroke = Color.primary.opacity(0.28)

    /// Partial coverage is the measured fill plus an accessibility-safe badge
    /// drawn by the cell (diagonal mark), not a separate color to memorize.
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

    static let cardRadius: CGFloat = 10
    static let cellRadius: CGFloat = 3
    static let cellSpacing: CGFloat = 3
    static let cellSize: CGFloat = 12

    // MARK: - Type

    static let cardValueFont = Font.system(.title2, design: .rounded).weight(.semibold)
    static let monoCaption = Font.caption.monospacedDigit()
    static let monoBody = Font.callout.monospacedDigit()
}
