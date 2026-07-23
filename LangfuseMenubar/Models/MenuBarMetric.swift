import Foundation

/// Menu bar display metric (cost, tokens, observations, or icon-only).
enum MenuBarMetric: String, CaseIterable, Identifiable, Sendable {
    case cost
    case tokens
    case observations
    case icon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cost: return "Today’s cost"
        case .tokens: return "Today’s tokens"
        case .observations: return "Observations"
        case .icon: return "Icon only"
        }
    }
}

/// How often to poll Langfuse totals (minutes).
/// Default is 30 minutes to stay well under Metrics API rate budgets.
/// Breakdown (top models + errors) is refreshed on a separate hourly cadence.
enum RefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case one = 1
    case five = 5
    case fifteen = 15
    case thirty = 30

    /// Default when preference key is missing.
    static let `default`: RefreshInterval = .thirty

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .one: return "1 minute"
        case .five: return "5 minutes"
        case .fifteen: return "15 minutes"
        case .thirty: return "30 minutes"
        }
    }

    var timeInterval: TimeInterval {
        TimeInterval(rawValue * 60)
    }
}
