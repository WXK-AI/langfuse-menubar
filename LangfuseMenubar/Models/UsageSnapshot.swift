import Foundation

/// Last successful usage snapshot shown in the menu bar / popover.
struct UsageSnapshot: Equatable, Sendable {
    var todayCost: Double?
    var refreshedAt: Date
    var hostString: String

    init(todayCost: Double?, refreshedAt: Date = Date(), hostString: String = "") {
        self.todayCost = todayCost
        self.refreshedAt = refreshedAt
        self.hostString = hostString
    }

    static let empty = UsageSnapshot(todayCost: nil, refreshedAt: .distantPast, hostString: "")
}
