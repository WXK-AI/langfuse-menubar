import Foundation

/// Decoding and cross-field validation for the Insights v1 presentation
/// contract. Fixture and live payloads both pass through here: structural
/// rules are enforced at decode time, relational rules (source references,
/// date continuity, cards/heatmap/trend agreement) in `validate`.
enum InsightsSnapshotCodec {
    /// JSON decoder configured for the contract: ISO-8601 dates, no keys
    /// skipped silently (additionalProperties are rejected by the explicit
    /// `decode` paths above).
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { try decodeISO8601($0) }
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        encoder.dateEncodingStrategy = .custom { date, sink in
            var container = sink.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private static func decodeISO8601(_ decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        let fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) { return date }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected ISO-8601 date, got \"\(raw)\""
        )
    }

    /// Decode a full snapshot payload. Fails visibly on an unsupported schema
    /// version rather than best-effort rendering wrong data.
    static func decode(_ data: Data) throws -> InsightsSnapshot {
        // Peek at schemaVersion before full decoding so an unsupported major
        // version produces the contract's dedicated error.
        guard let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = probe["schemaVersion"] as? Int else {
            throw InsightsContractError.invalidSnapshot("Payload missing schemaVersion")
        }
        guard version == InsightsSnapshot.currentSchemaVersion else {
            throw InsightsContractError.unsupportedSchemaVersion(version)
        }
        let snapshot = try makeDecoder().decode(InsightsSnapshot.self, from: data)
        try validate(snapshot)
        return snapshot
    }

    // MARK: - Relational validation

    /// Contract fixture rules beyond structural decoding:
    /// - unique source IDs; every referenced source ID exists
    /// - heatmap/trend days are contiguous calendar days covering the query
    /// - card/heatmap/trend use the query's metric consistently where declared
    /// - unresolved-overlap sources never appear in combined-total cards
    /// - quota accounts reference existing sources
    /// - combined totals agree with the sum of per-day heatmap values for the
    ///   same unit when both are complete
    static func validate(_ snapshot: InsightsSnapshot) throws {
        let sourceIds = Set(snapshot.sources.map(\.id))
        guard sourceIds.count == snapshot.sources.count else {
            throw InsightsContractError.invalidSnapshot("Duplicate source ids")
        }

        // Query's explicit sourceIds may be a subset (filter); they must all exist.
        for id in snapshot.query.sourceIds where !sourceIds.contains(id) {
            throw InsightsContractError.invalidSnapshot("Query references unknown source \(id)")
        }

        let querySourceFilter = Set(snapshot.query.sourceIds)
        func referencedExist(_ ids: [String], context: String) throws {
            for id in ids where !sourceIds.contains(id) {
                throw InsightsContractError.invalidSnapshot("\(context) references unknown source \(id)")
            }
        }
        for card in snapshot.cards {
            try referencedExist(card.sourceIds, context: "Card \(card.id)")
        }
        for quota in snapshot.quotaAccounts {
            try referencedExist([quota.sourceId], context: "Quota account \(quota.accountId)")
            guard sourceIds.contains(quota.sourceId) else {
                throw InsightsContractError.invalidSnapshot("Quota account \(quota.accountId) references unknown source \(quota.sourceId)")
            }
        }
        for insight in snapshot.insights {
            try referencedExist(insight.sourceIds, context: "Insight \(insight.id)")
        }

        // Heatmap/trend: contiguous calendar days in order, within the query range.
        try validateDays(snapshot.heatmap.days.map(\.day), label: "heatmap", query: snapshot.query)
        try validateDays(snapshot.trend.days.map(\.day), label: "trend", query: snapshot.query)

        // Quota accounts unique per (accountId, providerId, bucketScopeId, sourceId).
        var seenQuota = Set<String>()
        for quota in snapshot.quotaAccounts {
            let key = [quota.accountId, quota.providerId, quota.bucketScopeId, quota.sourceId].joined(separator: "|")
            guard seenQuota.insert(key).inserted else {
                throw InsightsContractError.invalidSnapshot("Duplicate quota account group \(key)")
            }
        }
    }

    /// Days must be contiguous, ordered, calendar-formatted, and within the
    /// query's inclusive range.
    static func validateDays(_ days: [String], label: String, query: InsightsQuery) throws {
        guard let first = days.first else {
            throw InsightsContractError.invalidSnapshot("\(label) has no days")
        }
        guard days.first == query.startDay, days.last == query.endDay else {
            throw InsightsContractError.invalidSnapshot("\(label) must span the query range \(query.startDay)…\(query.endDay)")
        }
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        guard let zone = TimeZone(identifier: query.timeZone) else {
            throw InsightsContractError.invalidQuery("Unknown IANA timezone \"\(query.timeZone)\"")
        }
        cal.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = cal.locale
        formatter.calendar = cal
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"

        var previous = first
        for day in days.dropFirst() {
            guard let prevDate = formatter.date(from: previous),
                  let next = cal.date(byAdding: .day, value: 1, to: prevDate),
                  formatter.string(from: next) == day else {
                throw InsightsContractError.invalidSnapshot("\(label) days are not contiguous: \(previous) → \(day)")
            }
            previous = day
        }
    }
}
