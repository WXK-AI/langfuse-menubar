import Foundation

/// Minimal Observations API v2 list payload.
/// Only `data[].startTime` is used for last-activity; unknown keys are ignored by Codable.
struct ObservationsListResponse: Decodable, Equatable, Sendable {
    let data: [ObservationCore]
}

/// Core observation fields only. Do not add input/output/prompt/metadata decoding.
struct ObservationCore: Decodable, Equatable, Sendable {
    /// Parsed ISO-8601 start time (fractional seconds optional). Nil when missing/unparseable.
    let startTime: Date?

    init(startTime: Date?) {
        self.startTime = startTime
    }

    private enum CodingKeys: String, CodingKey {
        case startTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Decode only startTime; never touch input/output/metadata even if present.
        if let string = try container.decodeIfPresent(String.self, forKey: .startTime) {
            startTime = ObservationsResponseDecoder.parseISO8601(string)
        } else if let seconds = try container.decodeIfPresent(Double.self, forKey: .startTime) {
            startTime = Date(timeIntervalSince1970: seconds)
        } else {
            startTime = nil
        }
    }
}

enum ObservationsResponseDecoder {
    /// Decode list response; returns first observation's `startTime`, or nil when empty/missing.
    static func latestActivity(from data: Data) throws -> Date? {
        let response: ObservationsListResponse
        do {
            response = try JSONDecoder().decode(ObservationsListResponse.self, from: data)
        } catch {
            throw AppError.malformedResponse("Could not decode observations payload.")
        }
        return response.data.first?.startTime
    }

    /// Parse a single ISO-8601 timestamp string (fractional seconds optional).
    static func parseISO8601(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractionalFormatter.date(from: trimmed) {
            return date
        }
        return plainFormatter.date(from: trimmed)
    }

    // MARK: - Private

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
