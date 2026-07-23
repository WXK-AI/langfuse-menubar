import Foundation

/// Menu bar display metric. Vertical slice uses cost only; others reserved for later.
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

/// How often to poll Langfuse (minutes).
enum RefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case one = 1
    case five = 5
    case fifteen = 15
    case thirty = 30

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
