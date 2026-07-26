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

    struct TimeDimension: Encodable, Equatable {
        let granularity: String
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
        let timeDimension: TimeDimension?
        let orderBy: [OrderBy]
        let config: Config

        init(
            view: String,
            metrics: [MetricSpec],
            dimensions: [Dimension],
            filters: [String],
            fromTimestamp: String,
            toTimestamp: String,
            timeDimension: TimeDimension? = nil,
            orderBy: [OrderBy],
            config: Config
        ) {
            self.view = view
            self.metrics = metrics
            self.dimensions = dimensions
            self.filters = filters
            self.fromTimestamp = fromTimestamp
            self.toTimestamp = toTimestamp
            self.timeDimension = timeDimension
            self.orderBy = orderBy
            self.config = config
        }

        private enum CodingKeys: String, CodingKey {
            case view, metrics, dimensions, filters, fromTimestamp, toTimestamp
            case timeDimension, orderBy, config
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(view, forKey: .view)
            try container.encode(metrics, forKey: .metrics)
            try container.encode(dimensions, forKey: .dimensions)
            try container.encode(filters, forKey: .filters)
            try container.encode(fromTimestamp, forKey: .fromTimestamp)
            try container.encode(toTimestamp, forKey: .toTimestamp)
            try container.encodeIfPresent(timeDimension, forKey: .timeDimension)
            try container.encode(orderBy, forKey: .orderBy)
            try container.encode(config, forKey: .config)
        }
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

    /// Per-model usage: cost plus input/output/total tokens and observation
    /// count, grouped by providedModelName. Servers that reject the extra
    /// measures fall back to `costByModelQuery`.
    static func usageByModelQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [
                MetricSpec(measure: "totalCost", aggregation: "sum"),
                MetricSpec(measure: "inputTokens", aggregation: "sum"),
                MetricSpec(measure: "outputTokens", aggregation: "sum"),
                MetricSpec(measure: "totalTokens", aggregation: "sum"),
                MetricSpec(measure: "count", aggregation: "count")
            ],
            dimensions: [Dimension(field: "providedModelName")],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            orderBy: [OrderBy(field: "sum_totalCost", direction: "desc")],
            config: Config(row_limit: 10)
        )
    }

    /// Top models by cost (providedModelName dimension, ordered desc).
    /// Legacy fallback for `usageByModelQuery`; assembler filters missing costs.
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

    /// Seven daily total-cost rows, oldest first (used by the popover sparkline).
    static func weeklyCostSeriesQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [MetricSpec(measure: "totalCost", aggregation: "sum")],
            dimensions: [],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            timeDimension: TimeDimension(granularity: "day"),
            orderBy: [OrderBy(field: "time_dimension", direction: "asc")],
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
