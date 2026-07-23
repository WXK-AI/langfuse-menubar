import Foundation

/// Flexible decoding for Metrics API v2 responses.
/// Typical shape: {"data":[{"sum_totalCost":"1.42"}]} — numeric fields often strings.
struct MetricsResponse: Decodable, Equatable, Sendable {
    let data: [MetricsDataRow]?

    struct MetricsDataRow: Decodable, Equatable, Sendable {
        private let storage: [String: FlexibleNumber]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            storage = (try? container.decode([String: FlexibleNumber].self)) ?? [:]
        }

        init(storage: [String: FlexibleNumber]) {
            self.storage = storage
        }

        func double(forKey key: String) -> Double? {
            storage[key]?.doubleValue
        }

        var sumTotalCost: Double? {
            double(forKey: "sum_totalCost")
        }
    }

    /// First row's sum_totalCost, or nil if missing/empty.
    var firstSumTotalCost: Double? {
        guard let rows = data, let first = rows.first else { return nil }
        return first.sumTotalCost
    }
}

/// JSON number that may arrive as number, string, or null.
struct FlexibleNumber: Decodable, Equatable, Sendable {
    let doubleValue: Double?

    init(doubleValue: Double?) {
        self.doubleValue = doubleValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            doubleValue = nil
            return
        }
        if let d = try? container.decode(Double.self) {
            doubleValue = d
            return
        }
        if let i = try? container.decode(Int.self) {
            doubleValue = Double(i)
            return
        }
        if let s = try? container.decode(String.self) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "null" {
                doubleValue = nil
            } else {
                doubleValue = Double(trimmed)
            }
            return
        }
        doubleValue = nil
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
