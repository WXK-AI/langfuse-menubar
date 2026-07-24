import Foundation

/// Flexible decoding for Metrics API v2 responses.
/// Typical shape: `{"data":[{"sum_totalCost":"1.42","providedModelName":"gpt-4o"}]}`
/// Numeric fields often arrive as strings; dimension values are strings (or rarely numbers).
/// `data` is required by the OpenAPI contract (may be an empty array).
struct MetricsResponse: Decodable, Equatable, Sendable {
    let data: [MetricsDataRow]

    struct MetricsDataRow: Decodable, Equatable, Sendable {
        private let storage: [String: FlexibleValue]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            // Rows must be JSON objects of FlexibleValues — never silently empty.
            storage = try container.decode([String: FlexibleValue].self)
        }

        init(storage: [String: FlexibleValue]) {
            self.storage = storage
        }

        func double(forKey key: String) -> Double? {
            storage[key]?.doubleValue
        }

        func dimensionValue(_ key: String) -> String? {
            storage[key]?.stringValue
        }

        var sumTotalCost: Double? { double(forKey: "sum_totalCost") }
        var sumTotalTokens: Double? { double(forKey: "sum_totalTokens") }
        var countCount: Double? { double(forKey: "count_count") }
        var avgLatency: Double? { double(forKey: "avg_latency") }
        var p95Latency: Double? { double(forKey: "p95_latency") }
    }

    /// First row's sum_totalCost, or nil if missing/empty.
    var firstSumTotalCost: Double? {
        guard let first = data.first else { return nil }
        return first.sumTotalCost
    }

    var firstRow: MetricsDataRow? {
        data.first
    }
}

/// JSON value that may arrive as number, string, or null.
/// Used for both metric measures and dimension labels.
struct FlexibleValue: Decodable, Equatable, Sendable {
    private let rawDouble: Double?
    private let rawString: String?

    init(doubleValue: Double?) {
        self.rawDouble = doubleValue
        self.rawString = nil
    }

    init(stringValue: String?) {
        self.rawDouble = nil
        self.rawString = stringValue
    }

    var doubleValue: Double? {
        if let rawDouble { return rawDouble }
        if let rawString {
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "null" {
                return nil
            }
            return Double(trimmed)
        }
        return nil
    }

    var stringValue: String? {
        if let rawString { return rawString }
        if let rawDouble {
            if rawDouble.rounded() == rawDouble,
               rawDouble >= Double(Int.min),
               rawDouble <= Double(Int.max) {
                return String(Int(rawDouble))
            }
            return String(rawDouble)
        }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            rawDouble = nil
            rawString = nil
            return
        }
        if let d = try? container.decode(Double.self) {
            rawDouble = d
            rawString = nil
            return
        }
        if let i = try? container.decode(Int.self) {
            rawDouble = Double(i)
            rawString = nil
            return
        }
        if let s = try? container.decode(String.self) {
            rawString = s
            rawDouble = nil
            return
        }
        throw DecodingError.typeMismatch(
            FlexibleValue.self,
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Expected null, number, or string for metrics value."
            )
        )
    }
}

/// Back-compat alias used by older call sites / tests that only need numeric decoding.
struct FlexibleNumber: Decodable, Equatable, Sendable {
    let doubleValue: Double?

    init(doubleValue: Double?) {
        self.doubleValue = doubleValue
    }

    init(from decoder: Decoder) throws {
        let value = try FlexibleValue(from: decoder)
        doubleValue = value.doubleValue
    }
}

enum MetricsResponseDecoder {
    static func decode(_ data: Data) throws -> MetricsResponse {
        do {
            return try JSONDecoder().decode(MetricsResponse.self, from: data)
        } catch {
            throw AppError.malformedResponse("Could not decode metrics payload.")
        }
    }

    static func extractTodayCost(from data: Data) throws -> Double? {
        let response = try decode(data)
        return response.firstSumTotalCost
    }
}
