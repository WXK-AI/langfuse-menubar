import Foundation

/// Builds Metrics API v2 `query` JSON objects.
enum MetricsQueryBuilder {
    struct MetricSpec: Encodable, Equatable {
        let measure: String
        let aggregation: String
    }

    struct Config: Encodable, Equatable {
        let row_limit: Int
    }

    struct Query: Encodable, Equatable {
        let view: String
        let metrics: [MetricSpec]
        let dimensions: [String]
        let filters: [String]
        let fromTimestamp: String
        let toTimestamp: String
        let config: Config
    }

    /// Today's totalCost sum over observations (no dimensions).
    static func todayCostQuery(from: Date, to: Date) -> Query {
        Query(
            view: "observations",
            metrics: [MetricSpec(measure: "totalCost", aggregation: "sum")],
            dimensions: [],
            filters: [],
            fromTimestamp: DateRangeCalculator.iso8601UTCString(from: from),
            toTimestamp: DateRangeCalculator.iso8601UTCString(from: to),
            config: Config(row_limit: 10)
        )
    }

    static func todayCostQueryJSONString(from: Date, to: Date) throws -> String {
        let query = todayCostQuery(from: from, to: to)
        return try encodeToJSONString(query)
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
            "dimensions": [String](),
            "filters": [String](),
            "fromTimestamp": DateRangeCalculator.iso8601UTCString(from: from),
            "toTimestamp": DateRangeCalculator.iso8601UTCString(from: to),
            "config": ["row_limit": 10]
        ]
    }
}
