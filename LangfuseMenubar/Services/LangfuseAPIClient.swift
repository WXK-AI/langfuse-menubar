import Foundation

/// Options controlling which Metrics API queries a single fetch issues.
struct MetricsFetchOptions: Sendable, Equatable {
    /// When true, also run the breakdown pack (cost-by-model + count-by-level + daily cost sparkline).
    /// Langfuse Metrics API v2 allows one dimensions set per query, so breakdown
    /// still needs three HTTP requests, fired together when due.
    var includeBreakdown: Bool

    init(includeBreakdown: Bool = true) {
        self.includeBreakdown = includeBreakdown
    }

    static let totalsOnly = MetricsFetchOptions(includeBreakdown: false)
    static let full = MetricsFetchOptions(includeBreakdown: true)
}

/// Result of the best-effort activity fetch. Distinguishes "server has no
/// core-only activity endpoint" from ordinary failures so the UI can say so
/// instead of silently retrying — the app never falls back to the legacy
/// content-bearing observations endpoint (privacy rule).
enum ActivityFetchResult: Equatable, Sendable {
    /// Core-only query answered; carries the latest observation time (nil = empty window).
    case fetched(Date?)
    /// v2 core-fields endpoint does not exist on this server. Aggregate metrics
    /// keep working; activity stays hidden.
    case unsupported
}

protocol LangfuseAPIClienting: Sendable {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws
    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date,
        options: MetricsFetchOptions
    ) async throws -> DailyMetrics
    /// Per-section fetch: successful sections carry values; one section's 429 or
    /// failure never discards the others. Required-totals failure throws.
    /// `now` is the authoritative fetch time (the caller's injected clock) used
    /// for all section timestamps.
    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date,
        capabilities: CapabilityCache?
    ) async throws -> SectionedFetchResult
    /// Best-effort latest observation activity (`startTime`). Throws on 429; other failures may throw
    /// and callers should swallow non-rate-limit errors without invalidating metrics.
    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date?
    /// Core-only activity fetch with explicit server-support reporting.
    /// Throws on 429 and other HTTP errors; never issues a content-bearing request.
    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String,
        capabilities: CapabilityCache?,
        context: QueryContext?
    ) async throws -> ActivityFetchResult
}

extension LangfuseAPIClienting {
    /// Convenience: full pack (totals + breakdown). Prefer explicit options at call sites.
    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date
    ) async throws -> DailyMetrics {
        try await fetchDailyMetrics(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            now: now,
            options: .full
        )
    }

    /// Convenience without a capability cache (tests, one-shot callers).
    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date = Date()
    ) async throws -> SectionedFetchResult {
        try await fetchMetricsSections(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            context: context,
            sections: sections,
            now: now,
            capabilities: nil
        )
    }

    /// Convenience without a capability cache.
    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> ActivityFetchResult {
        try await fetchActivityCore(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            capabilities: nil,
            context: nil
        )
    }
}

struct LangfuseAPIClient: LangfuseAPIClienting, Sendable {
    /// Timeout for required (totals) metrics requests.
    static let primaryTimeout: TimeInterval = 30
    /// Shorter timeout for best-effort secondary queries (models, levels, latest activity).
    static let optionalTimeout: TimeInterval = 8
    /// Activity list is bounded to the trailing window (privacy + payload size).
    static let activityLookback: TimeInterval = 7 * 24 * 60 * 60

    private let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    /// Lightweight connection check: one totals request only (no models/levels).
    func testConnection(host: String, publicKey: String, secretKey: String) async throws {
        _ = try await fetchDailyMetrics(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            now: Date(),
            options: .totalsOnly
        )
    }

    /// Legacy whole-pack fetch, kept for compatibility. Delegates to the
    /// per-section path: a totals failure still throws, and an optional-section
    /// 429 throws after the successful sections have been assembled — matching
    /// the historical contract while sharing one transport implementation.
    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date = Date(),
        options: MetricsFetchOptions = .full
    ) async throws -> DailyMetrics {
        let context = QueryContext(
            connectionID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
            normalizedHost: (try? HostURLNormalizer.normalize(host))?.absoluteString ?? host,
            publicKey: publicKey,
            timeZoneIdentifier: Calendar.current.timeZone.identifier,
            dayStart: DateRangeCalculator.localDayBounds(now: now).start,
            dayEnd: DateRangeCalculator.localDayBounds(now: now).end,
            credentialRevision: 0
        )
        let sections: Set<MetricsQuerySection> = options.includeBreakdown
            ? Set(MetricsQuerySection.allCases)
            : [.totals]
        let result = try await fetchMetricsSections(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            context: context,
            sections: sections,
            now: now,
            capabilities: nil
        )

        if let error = result.outcome(for: .totals)?.error {
            throw error
        }
        // Historical contract: any optional-section 429 rethrows.
        for section in [MetricsQuerySection.models, .levels, .sparkline] {
            if let outcome = result.outcome(for: section),
               let error = outcome.error,
               case .rateLimited = error {
                throw error
            }
        }

        guard let totals = result.totals else {
            throw AppError.unknown("Totals missing from sectioned fetch.")
        }
        var metrics = totals
        if options.includeBreakdown {
            metrics.topModels = result.topModels ?? []
            metrics.health = result.health
            metrics.errorCount = result.health?.errorCount
            metrics.sparkline = result.sparkline ?? []
            metrics.modelsRefreshedAt = result.topModels != nil ? now : nil
            metrics.levelsRefreshedAt = result.health != nil ? now : nil
            metrics.sparklineRefreshedAt = result.sparkline != nil ? now : nil
            metrics.modelsQuerySucceeded = result.topModels != nil
            metrics.levelsQuerySucceeded = result.health != nil
            metrics.sparklineQuerySucceeded = result.sparkline != nil
        }
        metrics.compatibilityDegraded = result.compatibilityDegraded
        return metrics
    }

    /// Per-section fetch: each requested section resolves independently.
    /// Successful sections carry values and per-section outcomes; a 429 or other
    /// failure on one optional section never discards the others. A required
    /// totals failure throws after the optional sections settle, so their
    /// successes are still reported to the caller via the thrown result's context.
    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date,
        capabilities: CapabilityCache? = nil
    ) async throws -> SectionedFetchResult {
        // Section timestamps use the caller's authoritative fetch time (the
        // injected clock) so scheduling, cadence, and freshness are consistent.
        // The query window is the context's reporting day.
        let attemptedAt = now
        let baseURL = try HostURLNormalizer.normalize(host)
        let v2MetricsURL = HostURLNormalizer.metricsURL(host: baseURL)
        let legacyMetricsURL = HostURLNormalizer.legacyMetricsURL(host: baseURL)
        let bounds = (start: context.dayStart, end: context.dayEnd)

        let totalsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.dailyTotalsQuery(from: bounds.start, to: bounds.end)
        )
        let costOnlyQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.todayCostQuery(from: bounds.start, to: bounds.end)
        )

        // Capability-cached endpoint selection: a server known to lack v2 goes
        // straight to legacy until the re-probe interval elapses. A *fresh*
        // cache holds `.unknown` for both endpoints — that must not block the
        // initial probe of either one (older self-hosted servers answer only
        // legacy metrics), so an unknown legacy endpoint is still probeable.
        let v2Usable = capabilities?.capability(.metricsV2, for: context).isUsable(at: attemptedAt) ?? true
        let v2ProbeAllowed = capabilities?.capability(.metricsV2, for: context).shouldProbe(at: attemptedAt) ?? true
        let legacyUsable = capabilities?.capability(.metricsLegacy, for: context).isUsable(at: attemptedAt) ?? true
        let legacyProbeAllowed = capabilities?.capability(.metricsLegacy, for: context).shouldProbe(at: attemptedAt) ?? true

        var totals: (response: MetricsResponse, compatibilityDegraded: Bool)?
        var totalsError: AppError?
        // Whether totals established that the server only answers the legacy
        // metrics path (v2 404): the breakdown sections then target legacy too.
        var establishedLegacy = false
        if sections.contains(.totals) {
            do {
                if v2Usable || v2ProbeAllowed {
                    do {
                        totals = try await fetchRequiredTotals(
                            metricsURL: v2MetricsURL,
                            totalsQuery: totalsQuery,
                            costOnlyQuery: costOnlyQuery,
                            publicKey: publicKey,
                            secretKey: secretKey
                        )
                        capabilities?.markSupported(.metricsV2, for: context, at: attemptedAt)
                    } catch {
                        let mapped = AppError.map(error)
                        guard case .notFound = mapped, legacyUsable || legacyProbeAllowed else { throw mapped }
                        capabilities?.markUnsupported(.metricsV2, for: context, at: attemptedAt)
                        totals = try await fetchRequiredTotals(
                            metricsURL: legacyMetricsURL,
                            totalsQuery: totalsQuery,
                            costOnlyQuery: costOnlyQuery,
                            publicKey: publicKey,
                            secretKey: secretKey
                        )
                        capabilities?.markSupported(.metricsLegacy, for: context, at: attemptedAt)
                        establishedLegacy = true
                    }
                } else {
                    totals = try await fetchRequiredTotals(
                        metricsURL: legacyMetricsURL,
                        totalsQuery: totalsQuery,
                        costOnlyQuery: costOnlyQuery,
                        publicKey: publicKey,
                        secretKey: secretKey
                    )
                    capabilities?.markSupported(.metricsLegacy, for: context, at: attemptedAt)
                    establishedLegacy = true
                }
            } catch {
                let mapped = AppError.map(error)
                if case .cancelled = mapped { throw mapped }
                totalsError = mapped
            }
        }

        // Endpoint for the breakdown sections. A cached verdict is honored even
        // when totals was not requested in this pass, so a secondary-only fetch
        // against a legacy-only server does not re-probe v2 for every section.
        // With no verdict yet (fresh cache, secondary-only pass) the preferred
        // v2 endpoint is probed; totals-established legacy wins over everything.
        let v2Status = capabilities?.capability(.metricsV2, for: context).status
        let metricsURL: URL
        if establishedLegacy {
            metricsURL = legacyMetricsURL
        } else if case .unsupported = v2Status {
            metricsURL = legacyMetricsURL
        } else {
            metricsURL = v2MetricsURL
        }

        var result = SectionedFetchResult(
            totals: nil,
            compatibilityDegraded: totals?.compatibilityDegraded ?? false
        )

        if let totals {
            result.totals = DailyMetrics(
                totalCost: totals.response.firstRow?.sumTotalCost,
                totalTokens: totals.response.firstRow?.sumTotalTokens,
                observationCount: totals.response.firstRow?.countCount,
                avgLatencyMs: totals.response.firstRow?.avgLatency,
                p95LatencyMs: totals.response.firstRow?.p95Latency,
                totalsRefreshedAt: attemptedAt
            )
            result.record(.success(.totals, attemptedAt: attemptedAt))
        } else if sections.contains(.totals), let totalsError {
            result.record(.failure(
                .totals,
                attemptedAt: attemptedAt,
                error: totalsError,
                rateLimitedUntil: totalsError.rateLimitedResume
            ))
        }

        let wantsModels = sections.contains(.models)
        let wantsLevels = sections.contains(.levels)
        let wantsSparkline = sections.contains(.sparkline)

        // A totals 429 means the shared Metrics bucket is exhausted: issuing
        // the secondary requests anyway would burn more of the same bucket and
        // each would 429 too. Stop all new metrics work for this pass.
        let totalsRateLimited: Bool
        if let totalsError, case .rateLimited = totalsError {
            totalsRateLimited = true
        } else {
            totalsRateLimited = false
        }

        if !totalsRateLimited, wantsModels || wantsLevels || wantsSparkline {
            let modelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.usageByModelQuery(from: bounds.start, to: bounds.end)
            )
            let legacyModelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.costByModelQuery(from: bounds.start, to: bounds.end)
            )
            let levelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.countByLevelQuery(from: bounds.start, to: bounds.end)
            )
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: now)
            let weeklyStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
            let sparklineQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.weeklyCostSeriesQuery(from: weeklyStart, to: now)
            )

            // Hoist all throwing URL construction before async let (Swift 6 strict concurrency).
            let modelsURL = try metricsURLWithQuery(metricsURL, queryJSON: modelsQuery)
            let legacyModelsURL = try metricsURLWithQuery(metricsURL, queryJSON: legacyModelsQuery)
            let levelsURL = try metricsURLWithQuery(metricsURL, queryJSON: levelsQuery)
            let sparklineURL = try metricsURLWithQuery(metricsURL, queryJSON: sparklineQuery)

            async let modelsPayload: SectionPayload = wantsModels
                ? Self.fetchOptionalSection(
                    .models,
                    url: modelsURL,
                    publicKey: publicKey,
                    secretKey: secretKey,
                    timeout: Self.optionalTimeout,
                    session: urlSession,
                    attemptedAt: attemptedAt
                )
                : SectionPayload.disabled(.models, attemptedAt: attemptedAt)
            async let levelsPayload: SectionPayload = wantsLevels
                ? Self.fetchOptionalSection(
                    .levels,
                    url: levelsURL,
                    publicKey: publicKey,
                    secretKey: secretKey,
                    timeout: Self.optionalTimeout,
                    session: urlSession,
                    attemptedAt: attemptedAt
                )
                : SectionPayload.disabled(.levels, attemptedAt: attemptedAt)
            async let sparklinePayload: SectionPayload = wantsSparkline
                ? Self.fetchOptionalSection(
                    .sparkline,
                    url: sparklineURL,
                    publicKey: publicKey,
                    secretKey: secretKey,
                    timeout: Self.optionalTimeout,
                    session: urlSession,
                    attemptedAt: attemptedAt
                )
                : SectionPayload.disabled(.sparkline, attemptedAt: attemptedAt)

            let mPayload = await modelsPayload
            let lPayload = await levelsPayload
            let sPayload = await sparklinePayload

            // Cancellation in a *requested* section aborts the whole pass as
            // cancellation. Unrequested sections carry a `.disabled` placeholder
            // whose error is never a real outcome and must be ignored — a pass
            // fetching any nonempty proper subset of the secondary sections
            // must not throw because of the sections it never asked about.
            if wantsModels, case .cancelled? = mPayload.outcome.error { throw AppError.cancelled }
            if wantsLevels, case .cancelled? = lPayload.outcome.error { throw AppError.cancelled }
            if wantsSparkline, case .cancelled? = sPayload.outcome.error { throw AppError.cancelled }

            if wantsModels {
                var modelsResponse = mPayload.response
                var modelsOutcome = mPayload.outcome
                // Older servers reject the extra usage measures with HTTP 400 —
                // the documented compatibility error. Retry once with the
                // compatible cost-only query so the models section degrades to
                // names + costs rather than disappearing. Timeouts, 5xx, 429s,
                // and malformed payloads do not trigger it.
                var needsCompatibilityRetry = false
                if modelsResponse == nil, case .httpStatus(400, _)? = modelsOutcome.error {
                    needsCompatibilityRetry = true
                }
                if needsCompatibilityRetry {
                    let legacyRes = await Self.fetchOptionalSection(
                        .models,
                        url: legacyModelsURL,
                        publicKey: publicKey,
                        secretKey: secretKey,
                        timeout: Self.optionalTimeout,
                        session: urlSession,
                        attemptedAt: attemptedAt
                    )
                    if let legacyResponse = legacyRes.response {
                        modelsResponse = legacyResponse
                        // The fallback produced a valid value: the section is
                        // successful (compatibility-degraded).
                        modelsOutcome = .success(.models, attemptedAt: attemptedAt)
                        result.modelsCompatibilityDegraded = true
                    } else if let legacyError = legacyRes.outcome.error {
                        // Preserve cancellation and authoritative 429 pauses;
                        // any other fallback failure becomes the section outcome.
                        if case .cancelled = legacyError {
                            throw AppError.cancelled
                        }
                        modelsOutcome = legacyRes.outcome
                    }
                    // A fallback that neither decoded nor failed hard (e.g.
                    // malformed legacy payload) keeps the original outcome.
                }
                result.record(modelsOutcome)
                if let modelsResponse {
                    result.topModels = DailyMetricsAssembler.modelCosts(from: modelsResponse)
                }
            }

            if wantsLevels {
                if let levelsResponse = lPayload.response,
                   let sample = DailyMetricsAssembler.healthSample(
                    from: levelsResponse,
                    windowStart: bounds.start,
                    windowEnd: bounds.end,
                    sampledAt: attemptedAt
                   ) {
                    result.health = sample
                    result.record(lPayload.outcome)
                } else if lPayload.outcome.succeeded {
                    // Decoded rows that cannot form a valid health sample
                    // (missing counts, blank levels) are a failure for this
                    // section, not a fresh success with no value.
                    result.record(.failure(
                        .levels,
                        attemptedAt: attemptedAt,
                        error: .malformedResponse("Level rows did not form a valid health sample.")
                    ))
                } else {
                    result.record(lPayload.outcome)
                }
            }

            if wantsSparkline {
                result.record(sPayload.outcome)
                if let sparklineResponse = sPayload.response {
                    result.sparkline = DailyMetricsAssembler.sparklinePoints(
                        from: sparklineResponse,
                        now: now,
                        calendar: calendar
                    )
                }
            }
        }

        return result
    }

    /// Latest observation activity via Observations API v2 core fields only.
    /// Returns the first observation's `startTime`, or `nil` when the list is empty.
    /// Throws on HTTP errors including 429 (caller applies rate-limit pause). Soft-callers may swallow non-429.
    ///
    /// Privacy rule: there is deliberately no legacy-endpoint fallback here.
    /// Langfuse v3's legacy observations endpoint returns complete rows including
    /// input/output/metadata; ignoring those fields in the decoder would not stop
    /// them from arriving in the HTTP response, and the README promises prompt and
    /// completion content is never fetched. Servers without the v2 core-fields
    /// endpoint report `.unsupported` via `fetchActivityCore` instead.
    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
        switch try await fetchActivityCore(host: host, publicKey: publicKey, secretKey: secretKey) {
        case .fetched(let date):
            return date
        case .unsupported:
            throw AppError.notFound
        }
    }

    /// Core-only activity fetch with explicit server-support reporting and
    /// optional capability caching. Issues exactly one request to the v2
    /// core-fields endpoint; a 404 marks the server unsupported (cached per
    /// context when provided) and no further request is made.
    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String,
        capabilities: CapabilityCache? = nil,
        context: QueryContext? = nil
    ) async throws -> ActivityFetchResult {
        let baseURL = try HostURLNormalizer.normalize(host)
        let now = Date()

        if let capabilities, let context {
            let capability = capabilities.capability(.observationsV2Core, for: context)
            if !capability.isUsable(at: now), !capability.shouldProbe(at: now) {
                return .unsupported
            }
        }

        let v2URL = try observationsURLWithQuery(
            HostURLNormalizer.observationsURL(host: baseURL),
            includeCoreFields: true,
            now: now
        )

        do {
            let data = try await performAuthenticatedGET(
                url: v2URL,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout
            )
            if let capabilities, let context {
                capabilities.markSupported(.observationsV2Core, for: context, at: now)
            }
            return .fetched(try ObservationsResponseDecoder.latestActivity(from: data))
        } catch {
            let mapped = AppError.map(error)
            guard case .notFound = mapped else { throw mapped }
            if let capabilities, let context {
                capabilities.markUnsupported(.observationsV2Core, for: context, at: now)
            }
            return .unsupported
        }
    }

    // MARK: - HTTP

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    /// One optional section's fetch payload: the outcome (success/failure class
    /// + 429 resume) plus the decoded response when the request returned
    /// decodable data. A 2xx whose body cannot be decoded is a *failure*
    /// (`malformedResponse`), not a success with a nil value — the scheduler
    /// must not advance `lastSuccess` over a payload that never produced a
    /// section value. An empty `data: []` remains a distinct valid success.
    struct SectionPayload: Sendable {
        var outcome: SectionFetchOutcome
        var response: MetricsResponse?

        /// Placeholder for a section that was not requested; its outcome is
        /// discarded by the caller and never recorded.
        static func disabled(_ section: MetricsQuerySection, attemptedAt: Date) -> SectionPayload {
            SectionPayload(
                outcome: .failure(section, attemptedAt: attemptedAt, error: .cancelled),
                response: nil
            )
        }
    }

    /// Fetch one optional section without throwing: 429 → failure with the
    /// authoritative resume time; cancellation → cancelled; other transport or
    /// HTTP errors → failure with the mapped class; malformed 2xx payloads →
    /// failure with `malformedResponse` so `lastSuccess` never advances over a
    /// value the section did not actually produce.
    private static func fetchOptionalSection(
        _ section: MetricsQuerySection,
        url: URL,
        publicKey: String,
        secretKey: String,
        timeout: TimeInterval,
        session: URLSession,
        attemptedAt: Date
    ) async -> SectionPayload {
        do {
            let data = try await performAuthenticatedGETStatic(
                url: url,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: timeout,
                session: session
            )
            do {
                let decoded = try MetricsResponseDecoder.decode(data)
                return SectionPayload(outcome: .success(section, attemptedAt: attemptedAt), response: decoded)
            } catch {
                return SectionPayload(
                    outcome: .failure(
                        section,
                        attemptedAt: attemptedAt,
                        error: .malformedResponse("Could not decode \(section.rawValue) payload.")
                    ),
                    response: nil
                )
            }
        } catch {
            let mapped = AppError.map(error)
            return SectionPayload(
                outcome: SectionedFetchResult.outcome(for: section, attemptedAt: attemptedAt, error: mapped),
                response: nil
            )
        }
    }

    /// Fetches required totals at one metrics endpoint. A 400 from a multi-metric
    /// query gets one cost-only retry for older servers; all other errors propagate.
    private func fetchRequiredTotals(
        metricsURL: URL,
        totalsQuery: String,
        costOnlyQuery: String,
        publicKey: String,
        secretKey: String
    ) async throws -> (response: MetricsResponse, compatibilityDegraded: Bool) {
        do {
            let data = try await performAuthenticatedGET(
                url: try metricsURLWithQuery(metricsURL, queryJSON: totalsQuery),
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.primaryTimeout
            )
            return (try MetricsResponseDecoder.decode(data), false)
        } catch {
            let mapped = AppError.map(error)
            guard case .httpStatus(400, _) = mapped else { throw mapped }

            let data = try await performAuthenticatedGET(
                url: try metricsURLWithQuery(metricsURL, queryJSON: costOnlyQuery),
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.primaryTimeout
            )
            return (try MetricsResponseDecoder.decode(data), true)
        }
    }

    private func metricsURLWithQuery(_ metricsURL: URL, queryJSON: String) throws -> URL {
        var components = URLComponents(url: metricsURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "query", value: queryJSON)]
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build metrics URL with query.")
        }
        return url
    }

    private func observationsURLWithQuery(
        _ observationsURL: URL,
        includeCoreFields: Bool,
        now: Date
    ) throws -> URL {
        var components = URLComponents(url: observationsURL, resolvingAgainstBaseURL: false)
        let from = now.addingTimeInterval(-Self.activityLookback)
        var items: [URLQueryItem] = []
        if includeCoreFields {
            // Hard privacy rule for v2: request the core field pack only.
            items.append(URLQueryItem(name: "fields", value: "core"))
        }
        items.append(contentsOf: [
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "fromStartTime", value: Self.iso8601Formatter.string(from: from)),
            URLQueryItem(name: "toStartTime", value: Self.iso8601Formatter.string(from: now)),
        ])
        components?.queryItems = items
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build observations URL.")
        }
        return url
    }

    private func performAuthenticatedGET(
        url: URL,
        publicKey: String,
        secretKey: String,
        timeout: TimeInterval = LangfuseAPIClient.primaryTimeout
    ) async throws -> Data {
        try await Self.performAuthenticatedGETStatic(
            url: url,
            publicKey: publicKey,
            secretKey: secretKey,
            timeout: timeout,
            session: urlSession
        )
    }

    private static func performAuthenticatedGETStatic(
        url: URL,
        publicKey: String,
        secretKey: String,
        timeout: TimeInterval,
        session: URLSession
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        BasicAuthHeader.apply(to: &request, publicKey: publicKey, secretKey: secretKey)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw AppError.mapURLError(urlError)
        } catch is CancellationError {
            throw AppError.cancelled
        } catch {
            throw AppError.map(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppError.network("Invalid response type.")
        }

        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 {
                let header = http.value(forHTTPHeaderField: "Retry-After")
                let resumeAt = RetryAfterParser.effectiveResumeAt(headerValue: header)
                throw AppError.rateLimited(retryAfter: resumeAt)
            }
            // Do not include body content that might leak internals; map status only.
            throw AppError.mapHTTP(statusCode: http.statusCode)
        }

        return data
    }
}
