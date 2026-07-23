import Foundation

/// Builds Metrics API v2 `query` JSON objects.
enum MetricsQueryBuilder {
    struct MetricSpec: Encodable, Equatable {
        let measure: String
        let aggregation: String
    }

    struct Dimension: Encodable, Equatable {
        let field: String
    }

    struct OrderBy: Encodable, Equatable {
        let field: String
        let direction: String
    }

    struct Config: Encodable, Equatable {
        let row_limit: Int
    }

    struct Query: Encodable, Equatable {
        let view: String
        let metrics: [MetricSpec]
        let dimensions: [Dimension]
        let filters: [String]
        let fromTimestamp: String
        let toTimestamp: String
        let orderBy: [OrderBy]
        let config: Config
    }

    // MARK: - Query builders

    /// Today's totalCost sum over observations (no dimensions). Kept for compatibility.
    static func todayCostQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [MetricSpec(measure: "totalCost", aggregation: "sum")],
            dimensions: [],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            orderBy: [],
            config: Config(row_limit: 10)
        )
    }

    /// Daily pack totals: cost, tokens, observation count, avg/p95 latency (no dimensions).
    static func dailyTotalsQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [
                MetricSpec(measure: "totalCost", aggregation: "sum"),
                MetricSpec(measure: "totalTokens", aggregation: "sum"),
                MetricSpec(measure: "count", aggregation: "count"),
                MetricSpec(measure: "latency", aggregation: "avg"),
                MetricSpec(measure: "latency", aggregation: "p95")
            ],
            dimensions: [],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            orderBy: [],
            config: Config(row_limit: 10)
        )
    }

    /// Top models by cost (providedModelName dimension, ordered desc).
    /// Fetches up to 10 rows; assembler filters missing costs and caps display at 3.
    static func costByModelQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [MetricSpec(measure: "totalCost", aggregation: "sum")],
            dimensions: [Dimension(field: "providedModelName")],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            orderBy: [OrderBy(field: "sum_totalCost", direction: "desc")],
            config: Config(row_limit: 10)
        )
    }

    /// Observation counts grouped by level (for ERROR tally). Best-effort on clients.
    static func countByLevelQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [MetricSpec(measure: "count", aggregation: "count")],
            dimensions: [Dimension(field: "level")],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            orderBy: [],
            config: Config(row_limit: 10)
        )
    }

    // MARK: - Encoding helpers

    static func todayCostQueryJSONString(from: Date, to: Date) throws -> String {
        try encodeToJSONString(todayCostQuery(from: from, to: to))
    }

    static func encodeToJSONString<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw AppError.malformedResponse("Could not encode metrics query as UTF-8.")
        }
        return string
    }

    /// Dictionary form for tests that assert structure without Codable round-trip.
    static func todayCostQueryDictionary(from: Date, to: Date) -> [String: Any] {
        [
            "view": "observations",
            "metrics": [
                ["measure": "totalCost", "aggregation": "sum"]
            ],
            "dimensions": [[String: String]](),
            "filters": [String](),
            "fromTimestamp": DateRangeCalculator.iso8601UTCString(from: from),
            "toTimestamp": DateRangeCalculator.iso8601UTCString(from: to),
            "orderBy": [[String: String]](),
            "config": ["row_limit": 10]
        ]
    }
}
