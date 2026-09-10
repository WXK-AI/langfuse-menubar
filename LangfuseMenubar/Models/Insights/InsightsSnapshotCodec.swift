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

    /// Contract rules beyond structural decoding:
    /// - unique source IDs; every referenced source ID exists
    /// - query-filter containment: with a non-empty query sourceIds filter,
    ///   cards/days/breakdown rows reference only filtered sources
    /// - heatmap/trend/breakdown source references resolve
    /// - heatmap/trend metric, unit, and timezone match the query
    /// - heatmap/trend days are contiguous calendar days covering the query
    /// - unresolved-overlap sources never appear in card source references
    /// - quota accounts reference existing sources and are unique per group
    /// - the period-total card agrees with the heatmap sum when both are
    ///   complete-coverage
    static func validate(_ snapshot: InsightsSnapshot) throws {
        let sourceIds = Set(snapshot.sources.map(\.id))
        guard sourceIds.count == snapshot.sources.count else {
            throw InsightsContractError.invalidSnapshot("Duplicate source ids")
        }

        // Query's explicit sourceIds may be a subset (filter); they must all exist.
        for id in snapshot.query.sourceIds where !sourceIds.contains(id) {
            throw InsightsContractError.invalidSnapshot("Query references unknown source \(id)")
        }
        let queryFilter = Set(snapshot.query.sourceIds)

        func referencedExist(_ ids: [String], context: String) throws {
            for id in ids where !sourceIds.contains(id) {
                throw InsightsContractError.invalidSnapshot("\(context) references unknown source \(id)")
            }
        }
        func withinFilter(_ ids: [String], context: String) throws {
            guard !queryFilter.isEmpty else { return }
            for id in ids where !queryFilter.contains(id) {
                throw InsightsContractError.invalidSnapshot("\(context) references source \(id) outside the query filter")
            }
        }

        // Unresolved overlap never enters combined totals; the contract
        // expects unresolved sources to be visibly excluded, so a card may
        // not reference them at all.
        let unresolvedSources = Set(
            snapshot.sources.filter { $0.overlapPolicy == .unresolved }.map(\.id)
        )

        for card in snapshot.cards {
            try referencedExist(card.sourceIds, context: "Card \(card.id)")
            try withinFilter(card.sourceIds, context: "Card \(card.id)")
            for id in card.sourceIds where unresolvedSources.contains(id) {
                throw InsightsContractError.invalidSnapshot(
                    "Card \(card.id) references source \(id) whose overlap is unresolved; unresolved measures never enter combined totals"
                )
            }
        }
        for day in snapshot.heatmap.days {
            try referencedExist(day.sourceIds, context: "Heatmap day \(day.day)")
            try withinFilter(day.sourceIds, context: "Heatmap day \(day.day)")
        }
        for point in snapshot.trend.days {
            try referencedExist(point.sourceIds, context: "Trend day \(point.day)")
            try withinFilter(point.sourceIds, context: "Trend day \(point.day)")
        }
        for breakdown in snapshot.breakdowns {
            for row in breakdown.rows {
                try referencedExist(row.sourceIds, context: "Breakdown \(breakdown.id) row \(row.id)")
                try withinFilter(row.sourceIds, context: "Breakdown \(breakdown.id) row \(row.id)")
            }
        }
        for quota in snapshot.quotaAccounts {
            try referencedExist([quota.sourceId], context: "Quota account \(quota.accountId)")
            // Quota accounts are connection state, not query-filtered data:
            // they may reference sources outside the current filter.
        }
        for insight in snapshot.insights {
            try referencedExist(insight.sourceIds, context: "Insight \(insight.id)")
        }

        // Metric/unit/timezone consistency with the query.
        let metricName = snapshot.query.metric.rawValue
        let expectedUnit = UsageAggregator.contractUnit(for: snapshot.query.metric)
        guard snapshot.heatmap.metric == metricName else {
            throw InsightsContractError.invalidSnapshot(
                "Heatmap metric \(snapshot.heatmap.metric) does not match query metric \(metricName)"
            )
        }
        guard snapshot.heatmap.unit == expectedUnit else {
            throw InsightsContractError.invalidSnapshot(
                "Heatmap unit \(snapshot.heatmap.unit.rawValue) is not the unit of metric \(metricName)"
            )
        }
        guard snapshot.heatmap.timeZone == snapshot.query.timeZone else {
            throw InsightsContractError.invalidSnapshot("Heatmap timezone does not match the query timezone")
        }
        guard snapshot.trend.metric == metricName else {
            throw InsightsContractError.invalidSnapshot(
                "Trend metric \(snapshot.trend.metric) does not match query metric \(metricName)"
            )
        }
        guard snapshot.trend.unit == expectedUnit else {
            throw InsightsContractError.invalidSnapshot(
                "Trend unit \(snapshot.trend.unit.rawValue) is not the unit of metric \(metricName)"
            )
        }

        // Trend/heatmap agreement before range validation: a count mismatch
        // is the more precise diagnosis than a range-span failure.
        guard snapshot.trend.days.count == snapshot.heatmap.days.count else {
            throw InsightsContractError.invalidSnapshot("Trend and heatmap cover different day counts")
        }
        for (trendDay, heatDay) in zip(snapshot.trend.days, snapshot.heatmap.days) {
            guard trendDay.day == heatDay.day else {
                throw InsightsContractError.invalidSnapshot("Trend and heatmap days diverge at \(heatDay.day)")
            }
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

        // Total consistency: a complete-coverage period-total card for the
        // query metric must equal the sum of complete-coverage heatmap values.
        // (Partial/unavailable periods are exempt — different coverage scopes
        // cannot be compared.) The period card is identified by id convention
        // ("period_tokens" or "periodTokens") plus the metric's unit, since
        // the schema does not declare card ids.
        let periodCardIds: Set<String> = [
            "period_" + metricName,
            "period" + metricName.capitalized,
        ]
        if let periodCard = snapshot.cards.first(where: { periodCardIds.contains($0.id) && $0.measure.unit == expectedUnit }),
           periodCard.measure.coverage == .complete,
           snapshot.heatmap.days.allSatisfy({ $0.coverage == .complete }) {
            guard let cardValue = periodCard.measure.value else {
                throw InsightsContractError.invalidSnapshot("Complete-coverage period card must carry a value")
            }
            let daySum = snapshot.heatmap.days.compactMap(\.value).reduce(0, +)
            guard abs(cardValue - daySum) <= max(1.0, daySum * 1e-9) else {
                throw InsightsContractError.invalidSnapshot(
                    "Period card \(periodCard.id) (\(cardValue)) disagrees with the heatmap sum (\(daySum))"
                )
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
