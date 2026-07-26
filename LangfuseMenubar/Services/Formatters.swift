import Foundation

enum Formatters {
    /// USD amount with presentation style. No currency conversion — API values are always USD.
    ///
    /// Rendering does not follow the user's locale. Amounts are always USD, and the menu-bar
    /// label reuses this text: locale currency formats can carry invisible spacing or direction
    /// marks, which give the status item an unpredictable intrinsic width.
    static func formatCost(
        _ value: Double?,
        style: CurrencyDisplayStyle = .symbol,
        placeholder: String = "—"
    ) -> String {
        guard let value, value.isFinite else { return placeholder }
        let magnitude = abs(value)
        // `amountFormatter` rounds half a cent up, so anything below that prints as "0.00":
        // drop the sign there rather than rendering -0.004 as "-$0.00".
        let sign = value < 0 && magnitude >= 0.005 ? "-" : ""
        let amount = amountFormatter.string(from: NSNumber(value: magnitude))
            ?? String(format: "%.2f", magnitude)
        switch style {
        case .symbol:
            return sign + "$" + amount
        case .code:
            return sign + "USD " + amount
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

    /// The locale `amountFormatter` is pinned to. Read by tests: without the pin the formatter
    /// falls back to `Locale.current`, which still looks right on a US machine and wrong elsewhere.
    static var amountFormatterLocale: Locale { amountFormatter.locale }

    /// Grouped two-decimal amount ("12,345.67"). The pinned locale is what does the work — it
    /// forces Latin digits and 3-3-3 grouping, where hi_IN would give "12,34,567.89" and ar_EG
    /// Arabic-Indic digits. The explicit separators only keep that shape if the locale data shifts.
    private static let amountFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.groupingSize = 3
        f.decimalSeparator = "."
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        // Half up, not the default half-even, so the sign check above matches what prints.
        f.roundingMode = .halfUp
        return f
    }()

    private static let absoluteTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
}
