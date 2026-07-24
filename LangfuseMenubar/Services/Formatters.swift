import Foundation

enum Formatters {
    /// USD amount with presentation style. No currency conversion — API values are always USD.
    static func formatCost(
        _ value: Double?,
        style: CurrencyDisplayStyle = .symbol,
        placeholder: String = "—"
    ) -> String {
        guard let value else { return placeholder }
        switch style {
        case .symbol:
            return currencyFormatter.string(from: NSNumber(value: value))
                ?? String(format: "$%.2f", value)
        case .code:
            // Explicit USD code; keep two decimal places and a stable "USD 1.42" shape.
            let absValue = abs(value)
            let sign = value < 0 ? "-" : ""
            return String(format: "%@USD %.2f", sign, absValue)
        }
    }

    static func formatCostDecimal(
        _ value: Decimal?,
        style: CurrencyDisplayStyle = .symbol,
        placeholder: String = "—"
    ) -> String {
        guard let value else { return placeholder }
        return formatCost((value as NSDecimalNumber).doubleValue, style: style, placeholder: placeholder)
    }

    /// Compact, locale-independent USD text for the constrained menu-bar label.
    ///
    /// The popover keeps using `formatCost`, which follows the user's locale.
    /// Keeping the status-item title to plain printable characters avoids invisible
    /// locale spacing/direction marks and gives it a predictable intrinsic width.
    static func formatMenuBarCost(
        _ value: Double?,
        style: CurrencyDisplayStyle = .symbol,
        placeholder: String = "—"
    ) -> String {
        guard let value, value.isFinite else { return placeholder }
        let magnitude = abs(value)
        let sign = value < 0 ? "-" : ""
        switch style {
        case .symbol:
            return String(format: "%@$%.2f", sign, magnitude)
        case .code:
            return String(format: "%@USD %.2f", sign, magnitude)
        }
    }

    /// Compact counts: 12.4K, 2.1M, 1.2B.
    static func formatCompactCount(_ value: Double?, placeholder: String = "—") -> String {
        guard let value else { return placeholder }
        let absValue = abs(value)
        let sign = value < 0 ? "-" : ""
        switch absValue {
        case 1_000_000_000...:
            return String(format: "%@%.1fB", sign, absValue / 1_000_000_000)
        case 1_000_000...:
            return String(format: "%@%.1fM", sign, absValue / 1_000_000)
        case 1_000...:
            return String(format: "%@%.1fK", sign, absValue / 1_000)
        default:
            if absValue.rounded() == absValue {
                return String(format: "%@%.0f", sign, absValue)
            }
            return String(format: "%@%.1f", sign, absValue)
        }
    }

    /// Latency in milliseconds; switches to seconds at ≥ 1000 ms (e.g. "420 ms", "1.2 s").
    static func formatLatencyMs(_ value: Double?, placeholder: String = "—") -> String {
        guard let value else { return placeholder }
        let absValue = abs(value)
        let sign = value < 0 ? "-" : ""
        if absValue >= 1000 {
            return String(format: "%@%.1f s", sign, absValue / 1000)
        }
        if absValue.rounded() == absValue {
            return String(format: "%@%.0f ms", sign, absValue)
        }
        return String(format: "%@%.0f ms", sign, absValue.rounded())
    }

    /// Whole-number count for errors etc. ("3").
    static func formatIntegerCount(_ value: Double?, placeholder: String = "—") -> String {
        guard let value else { return placeholder }
        return String(format: "%.0f", value.rounded())
    }

    /// Format a fraction `0...1` as a percent string (e.g. `0.05` → `"5.0%"`).
    static func formatPercent(_ fraction: Double?, placeholder: String = "—") -> String {
        guard let fraction else { return placeholder }
        return String(format: "%.1f%%", fraction * 100)
    }

    static func formatRelativeRefresh(_ date: Date, now: Date = Date()) -> String {
        if date == .distantPast {
            return "Never"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func formatAbsoluteTime(_ date: Date) -> String {
        if date == .distantPast { return "—" }
        return absoluteTimeFormatter.string(from: date)
    }

    private static let currencyFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    private static let absoluteTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
}
