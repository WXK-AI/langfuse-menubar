import Foundation

/// Flexible decoding for Metrics API v2 responses.
/// Typical shape: `{"data":[{"sum_totalCost":"1.42","providedModelName":"gpt-4o"}]}`
/// Numeric fields often arrive as strings; dimension values are strings (or rarely numbers).
/// `data` is required by the OpenAPI contract (may be an empty array).
struct MetricsResponse: Decodable, Equatable, Sendable {
    let data: [MetricsDataRow]

    struct MetricsDataRow: Decodable, Equatable, Sendable {
        private let storage: [String: FlexibleValue]

        /// Known measure keys: non-numeric non-empty strings are garbage and fail decode.
        private static let measureKeys: Set<String> = [
            "sum_totalCost",
            "sum_totalTokens",
            "sum_inputTokens",
            "sum_outputTokens",
            "count_count",
            "avg_latency",
            "p95_latency"
        ]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            // Rows must be JSON objects of FlexibleValues — never silently empty.
            let decoded = try container.decode([String: FlexibleValue].self)
            // Measure fields must not be non-numeric garbage strings (e.g. "invalid").
            for key in Self.measureKeys {
                if let value = decoded[key], value.isInvalidNumericString {
                    throw DecodingError.dataCorrupted(
                        DecodingError.Context(
                            codingPath: decoder.codingPath + [AnyCodingKey(key)],
                            debugDescription: "Invalid numeric metric string for key \(key)."
                        )
                    )
                }
            }
            storage = decoded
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

        var timeDimensionValue: String? { dimensionValue("time_dimension") }

        var sumTotalCost: Double? { double(forKey: "sum_totalCost") }
        var sumTotalTokens: Double? { double(forKey: "sum_totalTokens") }
        var sumInputTokens: Double? { double(forKey: "sum_inputTokens") }
        var sumOutputTokens: Double? { double(forKey: "sum_outputTokens") }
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
    /// True when a non-empty, non-"null" string failed Double parsing (garbage for measures).
    let isInvalidNumericString: Bool

    init(doubleValue: Double?) {
        self.rawDouble = doubleValue
        self.rawString = nil
        self.isInvalidNumericString = false
    }

    init(stringValue: String?) {
        self.rawDouble = nil
        self.rawString = stringValue
        if let stringValue {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "null" {
                self.isInvalidNumericString = false
            } else if Double(trimmed) != nil {
                self.isInvalidNumericString = false
            } else {
                self.isInvalidNumericString = true
            }
        } else {
            self.isInvalidNumericString = false
        }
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
            isInvalidNumericString = false
            return
        }
        if let d = try? container.decode(Double.self) {
            guard d.isFinite else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "Non-finite numeric metric value."
                    )
                )
            }
            rawDouble = d
            rawString = nil
            isInvalidNumericString = false
            return
        }
        if let i = try? container.decode(Int.self) {
            rawDouble = Double(i)
            rawString = nil
            isInvalidNumericString = false
            return
        }
        if let s = try? container.decode(String.self) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "null" {
                // Tolerated nil-like strings.
                rawDouble = nil
                rawString = s
                isInvalidNumericString = false
                return
            }
            if let d = Double(trimmed) {
                guard d.isFinite else {
                    throw DecodingError.dataCorrupted(
                        DecodingError.Context(
                            codingPath: decoder.codingPath,
                            debugDescription: "Non-finite numeric metric string."
                        )
                    )
                }
                // Parse into double at decode time (strict finite).
                rawDouble = d
                rawString = s
                isInvalidNumericString = false
                return
            }
            // Non-numeric string: OK for dimension labels; invalid if used as a measure key.
            rawDouble = nil
            rawString = s
            isInvalidNumericString = true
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
        if value.isInvalidNumericString {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Invalid numeric metric string."
                )
            )
        }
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

// MARK: - Coding helpers

private struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ string: String) {
        stringValue = string
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }
}
