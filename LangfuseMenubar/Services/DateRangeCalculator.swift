import Foundation

enum DateRangeCalculator {
    /// Start of local calendar day and start of next local day (exclusive end).
    static func localDayBounds(now: Date = Date(), calendar: Calendar = .current) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            return (start, start.addingTimeInterval(86_400))
        }
        return (start, end)
    }

    /// ISO8601 UTC with millisecond precision and `Z` suffix (Langfuse-friendly).
    static func iso8601UTCString(from date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    /// Fallback without fractional seconds if needed by callers.
    static func iso8601UTCStringNoFraction(from date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }
}
