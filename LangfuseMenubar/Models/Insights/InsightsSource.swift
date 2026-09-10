import Foundation

// MARK: - Source

/// One connector instance as the contract presents it. `id` identifies the
/// connector; harness/provider/account are separate opaque identifiers, any of
/// which may be null when a source cannot provide them.
struct InsightsSource: Equatable, Sendable, Codable {
    var id: String
    var displayName: String
    var harnessId: String?
    var providerId: String?
    var accountId: String?
    var state: ConnectionState
    var capabilities: Set<SourceCapability>
    /// First local day this source's data collection covers (yyyy-MM-dd), or
    /// null when collection has not started / is unknown.
    var collectionStartDay: String?
    var lastSuccessAt: Date?
    var overlapPolicy: OverlapPolicy
    var coverageNote: String?

    enum CodingKeys: String, CodingKey {
        case id, displayName, harnessId, providerId, accountId, state
        case capabilities, collectionStartDay, lastSuccessAt, overlapPolicy, coverageNote
    }

    init(
        id: String,
        displayName: String,
        harnessId: String?,
        providerId: String?,
        accountId: String?,
        state: ConnectionState,
        capabilities: Set<SourceCapability>,
        collectionStartDay: String?,
        lastSuccessAt: Date?,
        overlapPolicy: OverlapPolicy,
        coverageNote: String?
    ) {
        self.id = id
        self.displayName = displayName
        self.harnessId = harnessId
        self.providerId = providerId
        self.accountId = accountId
        self.state = state
        self.capabilities = capabilities
        self.collectionStartDay = collectionStartDay
        self.lastSuccessAt = lastSuccessAt
        self.overlapPolicy = overlapPolicy
        self.coverageNote = coverageNote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        harnessId = try container.decodeIfPresent(String.self, forKey: .harnessId)
        providerId = try container.decodeIfPresent(String.self, forKey: .providerId)
        accountId = try container.decodeIfPresent(String.self, forKey: .accountId)
        state = try container.decode(ConnectionState.self, forKey: .state)
        capabilities = try container.decode(Set<SourceCapability>.self, forKey: .capabilities)
        collectionStartDay = try container.decodeIfPresent(String.self, forKey: .collectionStartDay)
        lastSuccessAt = try container.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        overlapPolicy = try container.decode(OverlapPolicy.self, forKey: .overlapPolicy)
        coverageNote = try container.decodeIfPresent(String.self, forKey: .coverageNote)
        guard !id.isEmpty, !displayName.isEmpty else {
            throw InsightsContractError.invalidSource("Source id and displayName must be nonempty")
        }
        if let start = collectionStartDay, !InsightsQuery.isCalendarDate(start) {
            throw InsightsContractError.invalidSource("collectionStartDay must be yyyy-MM-dd")
        }
    }
}

/// Connection/collection state of a source, as the contract defines it.
enum ConnectionState: String, Equatable, Sendable, Codable, CaseIterable {
    case connected
    case collecting
    case stale
    case offline
    case authRequired
    case unsupported
    case disconnected
}

/// What a connector can actually supply. Unsupported capabilities are never
/// advertised; the contract's enum is closed.
enum SourceCapability: String, Equatable, Sendable, Codable, CaseIterable {
    case tokenHistory
    case requestHistory
    case turnHistory
    case sessionHistory
    case modelBreakdown
    case projectBreakdown
    case quotaWindows
    case apiCost
}

/// How this source's data participates in combined totals. Only resolved
/// `primary` measures enter a combined total; `supplemental` enriches
/// attribution without adding; `unresolved` overlap is shown, never summed.
enum OverlapPolicy: String, Equatable, Sendable, Codable, CaseIterable {
    case primary
    case supplemental
    case unresolved
}

// MARK: - Card

/// Backend-computed summary card. The UI formats; it never recomputes totals.
struct InsightsCard: Equatable, Sendable, Codable {
    var id: String
    var title: String
    var measure: InsightsMeasure
    var sourceIds: [String]
    var detail: String?

    init(id: String, title: String, measure: InsightsMeasure, sourceIds: [String], detail: String?) {
        self.id = id
        self.title = title
        self.measure = measure
        self.sourceIds = sourceIds
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        measure = try container.decode(InsightsMeasure.self, forKey: .measure)
        sourceIds = try container.decode([String].self, forKey: .sourceIds)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        let ids = Set(sourceIds)
        guard ids.count == sourceIds.count else {
            throw InsightsContractError.invalidSnapshot("Card \(id): sourceIds must be unique")
        }
    }
}

// MARK: - Heatmap / Trend days

/// One calendar day of the heatmap/trend: explicit date, value or null,
/// coverage, and the sources contributing to the value. Unknown-for-everyone
/// days are null + unavailable; unknown days never break streaks.
struct HeatmapDay: Equatable, Sendable, Codable {
    var day: String
    var value: Double?
    var coverage: InsightsCoverage
    var sourceIds: [String]

    init(day: String, value: Double?, coverage: InsightsCoverage, sourceIds: [String]) {
        self.day = day
        self.value = value
        self.coverage = coverage
        self.sourceIds = sourceIds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        day = try container.decode(String.self, forKey: .day)
        value = try container.decodeIfPresent(Double.self, forKey: .value)
        coverage = try container.decode(InsightsCoverage.self, forKey: .coverage)
        sourceIds = try container.decode([String].self, forKey: .sourceIds)
        guard InsightsQuery.isCalendarDate(day) else {
            throw InsightsContractError.invalidSnapshot("Heatmap day \(day) is not yyyy-MM-dd")
        }
        if value != nil {
            guard value!.isFinite, value! >= 0, value! <= 9_007_199_254_740_991, coverage != .unavailable else {
                throw InsightsContractError.invalidMeasure("Day \(day): invalid value/coverage pair")
            }
        } else {
            guard coverage == .unavailable else {
                throw InsightsContractError.invalidMeasure("Day \(day): null value requires unavailable coverage")
            }
        }
    }
}

struct InsightsHeatmap: Equatable, Sendable, Codable {
    var metric: String
    var unit: InsightsUnit
    var timeZone: String
    var days: [HeatmapDay]
}

struct UsageTrendPoint: Equatable, Sendable, Codable {
    var day: String
    var value: Double?
    var coverage: InsightsCoverage
    var sourceIds: [String]
}

struct InsightsTrend: Equatable, Sendable, Codable {
    var metric: String
    var unit: InsightsUnit
    var days: [UsageTrendPoint]
}

// MARK: - Breakdown

/// Attribution table for the selected metric. Breakdown rows are partitions or
/// partial attribution — they are never added to the overall total again.
struct UsageBreakdown: Equatable, Sendable, Codable {
    struct Row: Equatable, Sendable, Codable {
        var id: String
        var name: String
        var value: Double?
        var sourceIds: [String]
    }

    var id: String
    var title: String
    var metric: String
    var unit: InsightsUnit
    var coverage: InsightsCoverage
    var rows: [Row]
}

/// Contract-facing alias; the wire type is `UsageBreakdown`.
typealias InsightsBreakdown = UsageBreakdown

// MARK: - Quota

/// A provider account's quota group: one bucket scope observed through one
/// source, with independently reported windows. Shared accounts appear once
/// regardless of how many harnesses use them.
struct InsightsQuotaAccount: Equatable, Sendable, Codable {
    var accountId: String
    var providerId: String
    var displayName: String
    var planName: String?
    /// Provider/account/native limit-group identity — not a harness.
    var bucketScopeId: String
    /// The connector instance that last observed this account.
    var sourceId: String
    var state: QuotaState
    var origin: QuotaObservationOrigin
    var observedAt: Date?
    var staleAfter: Date?
    var windows: [InsightsQuotaWindow]
}

enum QuotaState: String, Equatable, Sendable, Codable, CaseIterable {
    case available
    case stale
    case unavailable
    case rateLimited
    case authRequired
    case disconnected
}

enum QuotaObservationOrigin: String, Equatable, Sendable, Codable, CaseIterable {
    case push
    case poll
    case session
    case manual
}

/// One native quota window (e.g. a five-hour rate-limit window). `usedPercent`
/// may exceed 100; the UI clamps only the drawn bar. Null reset means
/// unavailable; an expired reset renders stale/rechecking, never zero usage.
struct InsightsQuotaWindow: Equatable, Sendable, Codable {
    var id: String
    var label: String
    var durationMinutes: Int?
    var usedPercent: Double?
    var resetAt: Date?

    init(id: String, label: String, durationMinutes: Int?, usedPercent: Double?, resetAt: Date?) {
        self.id = id
        self.label = label
        self.durationMinutes = durationMinutes
        self.usedPercent = usedPercent
        self.resetAt = resetAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        durationMinutes = try container.decodeIfPresent(Int.self, forKey: .durationMinutes)
        usedPercent = try container.decodeIfPresent(Double.self, forKey: .usedPercent)
        resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        if let percent = usedPercent {
            guard percent.isFinite, percent >= 0, percent <= 9_007_199_254_740_991 else {
                throw InsightsContractError.invalidMeasure("Quota window \(id): invalid usedPercent")
            }
        }
        if let minutes = durationMinutes, minutes < 1 {
            throw InsightsContractError.invalidMeasure("Quota window \(id): durationMinutes must be ≥ 1")
        }
    }
}

// MARK: - Observations

/// Evidence-based observation tied to sources; `basis` distinguishes measured
/// from estimated statements.
struct InsightsObservation: Equatable, Sendable, Codable {
    var id: String
    var title: String
    var detail: String
    var basis: ObservationBasis
    var sourceIds: [String]
}

enum ObservationBasis: String, Equatable, Sendable, Codable, CaseIterable {
    case observed
    case estimated
}
