import Foundation

/// Value formatting for the Insights window. All functions are pure and
/// locale-pinned where digits reach the screen, so screenshots and VoiceOver
/// output stay deterministic.
enum InsightsFormatting {

    /// Shared fractional-seconds ISO-8601 parser used by the preview DTOs and
    /// (through it) every freshness calculation in the window. Falls back to
    /// whole-second timestamps, which the contract also permits.
    static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Tolerant ISO-8601 date-time parse (fractional or whole seconds).
    static func parseISO8601(_ raw: String) -> Date? {
        if let date = iso8601.date(from: raw) { return date }
        if let date = iso8601Whole.date(from: raw) { return date }
        return nil
    }

    private static let iso8601Whole: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Parses a contract calendar day (`yyyy-MM-dd`) in the given reporting
    /// time zone. Returns nil for malformed input — callers treat an
    /// unparseable day as unknown rather than guessing a date.
    static func date(forDay day: String, timeZone: TimeZone) -> Date? {
        dayFormatter(timeZone: timeZone).date(from: day)
    }

    /// Full day string for the reporting calendar ("Wednesday, 9 September 2026").
    static func fullDay(_ day: String, timeZone: TimeZone) -> String {
        guard let date = date(forDay: day, timeZone: timeZone) else { return day }
        let formatter = DateFormatter()
        formatter.calendar = gregorian(timeZone: timeZone)
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// Short axis label ("9 Sep").
    static func shortDay(_ day: String, timeZone: TimeZone) -> String {
        guard let date = date(forDay: day, timeZone: timeZone) else { return day }
        let formatter = DateFormatter()
        formatter.calendar = gregorian(timeZone: timeZone)
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return formatter.string(from: date)
    }

    static func gregorian(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    /// A reporting day ("2026-09-09") for a moment in time.
    static func dayString(for date: Date, timeZone: TimeZone) -> String {
        dayFormatter(timeZone: timeZone).string(from: date)
    }

    // MARK: - Measures

    /// Primary on-card value. Large counts abbreviate (36.8M); exact value is
    /// exposed through `exactValue` in tooltips and accessibility text.
    static func displayValue(_ measure: InsightsPreviewMeasure) -> String {
        guard let value = measure.value else { return "Unavailable" }
        return displayNumber(value, unit: measure.unit)
    }

    static func displayValue(value: Double?, unit: InsightsPreviewUnit) -> String {
        guard let value else { return "Unavailable" }
        return displayNumber(value, unit: unit)
    }

    static func displayNumber(_ value: Double, unit: InsightsPreviewUnit) -> String {
        switch unit {
        case .USD, .CNY, .EUR:
            return currency(value, code: unit.rawValue)
        case .percent:
            return percentString(value)
        case .days:
            return grouped(value)
        case .tokens, .requests, .turns, .sessions:
            return abbreviated(value)
        }
    }

    /// Exact grouped value ("36,780,768") for tooltips and VoiceOver.
    static func exactValue(_ measure: InsightsPreviewMeasure) -> String? {
        guard let value = measure.value else { return nil }
        switch measure.unit {
        case .USD, .CNY, .EUR:
            return currency(value, code: measure.unit.rawValue)
        case .percent:
            return percentString(value)
        default:
            return grouped(value)
        }
    }

    /// Compact axis/legend value ("400K").
    static func axisValue(_ value: Double, unit: InsightsPreviewUnit) -> String {
        switch unit {
        case .USD, .CNY, .EUR:
            return currency(value, code: unit.rawValue)
        case .percent:
            return percentString(value)
        default:
            return abbreviated(value)
        }
    }

    /// 365339 → "365K"; 36_780_768 → "36.8M"; 842 → "842".
    static func abbreviated(_ value: Double) -> String {
        let absValue = abs(value)
        switch absValue {
        case 1_000_000_000...:
            return trimmed(absValue / 1_000_000_000) + "B"
        case 1_000_000...:
            return trimmed(absValue / 1_000_000) + "M"
        case 1_000...:
            return trimmed(absValue / 1_000) + "K"
        default:
            return grouped(value)
        }
    }

    static func grouped(_ value: Double) -> String {
        groupedFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    static func percentString(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f%%", value)
        }
        return String(format: "%.1f%%", value)
    }

    static func currency(_ value: Double, code: String) -> String {
        let magnitude = abs(value)
        let rendered: String
        if magnitude >= 1000 {
            rendered = groupedFormatter.string(from: NSNumber(value: magnitude))
                ?? String(format: "%.2f", magnitude)
        } else {
            rendered = String(format: "%.2f", magnitude)
        }
        let sign = value < 0 ? "-" : ""
        switch code {
        case "USD": return "\(sign)$\(rendered)"
        case "EUR": return "\(sign)€\(rendered)"
        default: return "\(sign)\(code) \(rendered)"
        }
    }

    private static func trimmed(_ value: Double) -> String {
        if value >= 100 || value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    // MARK: - Basis and unit labels

    /// The contract's money distinction must survive to the label: an
    /// API-equivalent estimate is never rendered as money actually spent.
    static func basisLabel(_ basis: InsightsPreviewBasis) -> String {
        switch basis {
        case .reported: return "Reported"
        case .observed: return "Observed"
        case .estimated: return "Estimated"
        case .observedApiCost: return "Observed API cost"
        case .providerBilled: return "Provider billed"
        case .apiEquivalentEstimate: return "API-equivalent estimate"
        case .unavailable: return "Unavailable"
        }
    }

    static func unitNoun(_ unit: InsightsPreviewUnit, value: Double? = nil) -> String {
        switch unit {
        case .tokens: return value == 1 ? "token" : "tokens"
        case .requests: return value == 1 ? "request" : "requests"
        case .turns: return value == 1 ? "turn" : "turns"
        case .sessions: return value == 1 ? "session" : "sessions"
        case .days: return value == 1 ? "day" : "days"
        case .percent: return "percent"
        case .USD, .CNY, .EUR: return unit.rawValue
        }
    }

    static func coverageLabel(_ coverage: InsightsPreviewCoverage) -> String {
        switch coverage {
        case .complete: return "Complete"
        case .partial: return "Partial"
        case .unavailable: return "Unavailable"
        }
    }

    // MARK: - Freshness and quota text

    /// "Updated 3 min ago" / "Observed 2 hr ago" — relative to the supplied
    /// clock so demo fixtures stay stable.
    static func freshnessText(observedAt: Date?, now: Date) -> String? {
        guard let observedAt else { return nil }
        let interval = now.timeIntervalSince(observedAt)
        if interval < 45 { return "Updated just now" }
        return "Updated " + relativeInterval(interval) + " ago"
    }

    static func relativeInterval(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 1 { return "moments" }
        if minutes < 60 { return minutes == 1 ? "1 min" : "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? "1 hr" : "\(hours) hr" }
        let days = hours / 24
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// Reset/deadline text. A reset in the past is rendered as elapsed —
    /// never as proof the quota replenished.
    static func resetText(resetAt: Date?, now: Date) -> String? {
        guard let resetAt else { return nil }
        let interval = resetAt.timeIntervalSince(now)
        if interval <= 0 {
            return "Reset time passed " + relativeInterval(-interval) + " ago — awaiting confirmation"
        }
        let clock = shortDateTime.string(from: resetAt)
        if interval < 3600 {
            let minutes = max(1, Int((interval / 60).rounded()))
            return "Resets in \(minutes) min (\(clock))"
        }
        if interval < 86_400 {
            let hours = Int((interval / 3600).rounded())
            return "Resets in \(hours) hr (\(clock))"
        }
        let days = Int((interval / 86_400).rounded(.up))
        return "Resets in \(days) d (\(clock))"
    }

    /// Quota remaining derived only from a known used percentage.
    static func remainingPercent(usedPercent: Double?) -> Double? {
        guard let usedPercent else { return nil }
        return max(0, 100 - usedPercent)
    }

    /// Fraction for a drawn bar — clamped for display only; the reported
    /// percentage is never altered.
    static func clampedBarFraction(usedPercent: Double?) -> Double {
        guard let usedPercent else { return 0 }
        return min(max(usedPercent / 100, 0), 1)
    }

    // MARK: - Private

    private static func dayFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = gregorian(timeZone: timeZone)
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static let groupedFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let shortDateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("d MMM HH:mm")
        return formatter
    }()
}
