import Foundation

// MARK: - Snapshot

/// Complete immutable output of one Insights query, matching
/// `docs/insights/insights-v1.schema.json`. This is the presentation contract
/// between the backend and Kimi K3's UI — provider-specific payloads never
/// appear here. All payloads are values; publication replaces the whole
/// snapshot atomically.
struct InsightsSnapshot: Equatable, Sendable, Codable {
    /// Exactly 1 for v1; unsupported major versions must fail visibly.
    var schemaVersion: Int
    /// `live` or `demo`; demo data must be visibly labeled by the UI.
    var mode: InsightsMode
    /// UTC publication time — not proof every source just refreshed.
    var generatedAt: Date
    var query: InsightsQuery
    var sources: [InsightsSource]
    var cards: [InsightsCard]
    var heatmap: InsightsHeatmap
    var trend: InsightsTrend
    var breakdowns: [InsightsBreakdown]
    var quotaAccounts: [InsightsQuotaAccount]
    var insights: [InsightsObservation]

    /// Current contract version produced by this backend.
    static let currentSchemaVersion = 1
}

enum InsightsMode: String, Equatable, Sendable, Codable {
    case live
    case demo
}

// MARK: - Query

/// The query a snapshot answers: inclusive local date range, reporting
/// timezone, source filter, and the selected metric.
struct InsightsQuery: Equatable, Sendable, Codable {
    /// Inclusive start day, "yyyy-MM-dd" in `timeZone`.
    var startDay: String
    /// Inclusive end day, "yyyy-MM-dd" in `timeZone`.
    var endDay: String
    /// IANA reporting timezone identifier.
    var timeZone: String
    /// Connector instances included in this query. Empty = all sources.
    var sourceIds: [String]
    var metric: InsightsMetric

    enum CodingKeys: String, CodingKey {
        case startDay, endDay, timeZone, sourceIds, metric
    }

    init(startDay: String, endDay: String, timeZone: String, sourceIds: [String], metric: InsightsMetric) {
        self.startDay = startDay
        self.endDay = endDay
        self.timeZone = timeZone
        self.sourceIds = sourceIds
        self.metric = metric
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startDay = try container.decode(String.self, forKey: .startDay)
        endDay = try container.decode(String.self, forKey: .endDay)
        timeZone = try container.decode(String.self, forKey: .timeZone)
        sourceIds = try container.decode([String].self, forKey: .sourceIds)
        metric = try container.decode(InsightsMetric.self, forKey: .metric)
        try Self.validate(self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startDay, forKey: .startDay)
        try container.encode(endDay, forKey: .endDay)
        try container.encode(timeZone, forKey: .timeZone)
        try container.encode(sourceIds, forKey: .sourceIds)
        try container.encode(metric, forKey: .metric)
    }

    /// Structural validation: date order, calendar format, unique source IDs,
    /// and a valid IANA zone. Invalid queries fail visibly rather than
    /// producing quietly wrong dashboards.
    static func validate(_ query: InsightsQuery) throws {
        guard query.startDay <= query.endDay else {
            throw InsightsContractError.invalidQuery("startDay must not be after endDay")
        }
        for day in [query.startDay, query.endDay] where !Self.isCalendarDate(day) {
            throw InsightsContractError.invalidQuery("Day '\(day)' is not yyyy-MM-dd")
        }
        guard TimeZone(identifier: query.timeZone) != nil else {
            throw InsightsContractError.invalidQuery("Unknown IANA timezone '\(query.timeZone)'")
        }
        let ids = query.sourceIds
        guard Set(ids).count == ids.count else {
            throw InsightsContractError.invalidQuery("sourceIds must be unique")
        }
    }

    static func isCalendarDate(_ string: String) -> Bool {
        let parts = string.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        // Reject impossible days (2026-02-31, 2026-13-01) by round-tripping:
        // Calendar rolls over invalid components, so the reconstructed date
        // must land back on exactly the requested components.
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        let comps = DateComponents(year: year, month: month, day: day)
        guard let date = cal.date(from: comps) else { return false }
        let roundTripped = cal.dateComponents([.year, .month, .day], from: date)
        return roundTripped.year == year && roundTripped.month == month && roundTripped.day == day
    }
}

/// The metric a heatmap/trend/breakdown renders.
enum InsightsMetric: String, Equatable, Sendable, Codable, CaseIterable {
    case tokens
    case requests
    case turns
    case sessions
}

// MARK: - Measures

/// Unit a measure is expressed in. Only like units with compatible scope may
/// be aggregated; UI abbreviations never change stored values.
enum InsightsUnit: String, Equatable, Sendable, Codable, CaseIterable {
    case tokens
    case requests
    case turns
    case sessions
    case days
    case percent
    case USD
    case CNY
    case EUR
}

/// What a value is based on. Money bases stay distinct: an API-equivalent
/// estimate is not money actually spent, and none of them is an invoice.
enum InsightsBasis: String, Equatable, Sendable, Codable, CaseIterable {
    case reported
    case observed
    case estimated
    case observedApiCost
    case providerBilled
    case apiEquivalentEstimate
    case unavailable
}

/// How completely a value accounts for the expected inputs in scope.
enum InsightsCoverage: String, Equatable, Sendable, Codable, CaseIterable {
    /// All expected inputs within this query's time scope are accounted for.
    case complete
    /// Known contributions with incomplete coverage.
    case partial
    /// Unavailable — requires a null value.
    case unavailable
}

/// One measured quantity: value or null, with unit, basis, and coverage.
/// Missing data is unavailable, never zero; a zero requires coverage proving
/// the source was actually observed.
struct InsightsMeasure: Equatable, Sendable, Codable {
    var value: Double?
    var unit: InsightsUnit
    var basis: InsightsBasis
    var coverage: InsightsCoverage

    init(value: Double?, unit: InsightsUnit, basis: InsightsBasis, coverage: InsightsCoverage) {
        self.value = value
        self.unit = unit
        self.basis = basis
        self.coverage = coverage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent(Double.self, forKey: .value)
        unit = try container.decode(InsightsUnit.self, forKey: .unit)
        basis = try container.decode(InsightsBasis.self, forKey: .basis)
        coverage = try container.decode(InsightsCoverage.self, forKey: .coverage)
        try Self.validate(self)
    }

    /// Contract rules: values are finite and nonnegative; null value requires
    /// unavailable coverage and vice versa.
    static func validate(_ measure: InsightsMeasure) throws {
        if let value = measure.value {
            guard value.isFinite, value >= 0, value <= 9_007_199_254_740_991 else {
                throw InsightsContractError.invalidMeasure("Value must be finite, nonnegative, and a safe integer")
            }
            guard measure.coverage != .unavailable else {
                throw InsightsContractError.invalidMeasure("A non-null value cannot have unavailable coverage")
            }
        } else {
            guard measure.coverage == .unavailable else {
                throw InsightsContractError.invalidMeasure("A null value requires unavailable coverage")
            }
        }
    }
}

// MARK: - Errors

enum InsightsContractError: Error, Equatable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case invalidQuery(String)
    case invalidMeasure(String)
    case invalidSource(String)
    case invalidSnapshot(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Unsupported Insights schema version \\(v); this build supports \\(InsightsSnapshot.currentSchemaVersion)."
        case .invalidQuery(let d), .invalidMeasure(let d), .invalidSource(let d), .invalidSnapshot(let d):
            return d
        }
    }
}
