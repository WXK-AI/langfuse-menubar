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

protocol LangfuseAPIClienting: Sendable {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws
    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date,
        options: MetricsFetchOptions
    ) async throws -> DailyMetrics
    /// Best-effort latest observation activity (`startTime`). Throws on 429; other failures may throw
    /// and callers should swallow non-rate-limit errors without invalidating metrics.
    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date?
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

    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date = Date(),
        options: MetricsFetchOptions = .full
    ) async throws -> DailyMetrics {
        let baseURL = try HostURLNormalizer.normalize(host)
        var metricsURL = HostURLNormalizer.metricsURL(host: baseURL)
        let bounds = DateRangeCalculator.localDayBounds(now: now)

        let totalsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.dailyTotalsQuery(from: bounds.start, to: bounds.end)
        )
        let costOnlyQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.todayCostQuery(from: bounds.start, to: bounds.end)
        )

        // Totals first so a 429/error does not spend breakdown quota.
        let totalsResult: (response: MetricsResponse, compatibilityDegraded: Bool)
        do {
            totalsResult = try await fetchRequiredTotals(
                metricsURL: metricsURL,
                totalsQuery: totalsQuery,
                costOnlyQuery: costOnlyQuery,
                publicKey: publicKey,
                secretKey: secretKey
            )
        } catch {
            let mapped = AppError.map(error)
            guard case .notFound = mapped else { throw mapped }

            // Metrics API v2 is available on newer Langfuse releases. Self-hosted
            // v3 exposes the same query contract at the legacy public path.
            metricsURL = HostURLNormalizer.legacyMetricsURL(host: baseURL)
            totalsResult = try await fetchRequiredTotals(
                metricsURL: metricsURL,
                totalsQuery: totalsQuery,
                costOnlyQuery: costOnlyQuery,
                publicKey: publicKey,
                secretKey: secretKey
            )
        }

        // Breakdown pack: three separate queries (API cannot combine dimensions/time series).
        // Fired together with async let only when includeBreakdown is true.
        // Secondary 429s are rethrown so AppModel can pause metrics; other errors stay optional.
        var models: MetricsResponse?
        let levels: MetricsResponse?
        let sparkline: MetricsResponse?
        if options.includeBreakdown {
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
            let modelsURL = try metricsURLWithQuery(
                metricsURL,
                queryJSON: modelsQuery
            )
            let legacyModelsURL = try metricsURLWithQuery(
                metricsURL,
                queryJSON: legacyModelsQuery
            )
            let levelsURL = try metricsURLWithQuery(
                metricsURL,
                queryJSON: levelsQuery
            )
            let sparklineURL = try metricsURLWithQuery(
                metricsURL,
                queryJSON: sparklineQuery
            )

            async let modelsResult: Result<MetricsResponse?, Error> = Self.fetchOptionalMetrics(
                url: modelsURL,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout,
                session: urlSession
            )
            async let levelsResult: Result<MetricsResponse?, Error> = Self.fetchOptionalMetrics(
                url: levelsURL,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout,
                session: urlSession
            )
            async let sparklineResult: Result<MetricsResponse?, Error> = Self.fetchOptionalMetrics(
                url: sparklineURL,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout,
                session: urlSession
            )

            let mRes = await modelsResult
            let lRes = await levelsResult
            let sRes = await sparklineResult

            // Prefer rethrowing rate limits from any secondary query.
            for result in [mRes, lRes, sRes] {
                if case .failure(let error) = result, case .rateLimited = AppError.map(error) {
                    throw AppError.map(error)
                }
            }

            switch mRes {
            case .success(let value):
                models = value
            case .failure:
                models = nil
            }
            // Older servers reject the extra usage measures; retry cost-only
            // so the models section degrades to names + costs, not to nothing.
            if models == nil {
                let legacyRes = await Self.fetchOptionalMetrics(
                    url: legacyModelsURL,
                    publicKey: publicKey,
                    secretKey: secretKey,
                    timeout: Self.optionalTimeout,
                    session: urlSession
                )
                if case .failure(let error) = legacyRes, case .rateLimited = AppError.map(error) {
                    throw AppError.map(error)
                }
                if case .success(let value) = legacyRes {
                    models = value
                }
            }
            switch lRes {
            case .success(let value):
                levels = value
            case .failure:
                levels = nil
            }
            switch sRes {
            case .success(let value):
                sparkline = value
            case .failure:
                sparkline = nil
            }
        } else {
            models = nil
            levels = nil
            sparkline = nil
        }

        return DailyMetricsAssembler.assemble(
            totals: totalsResult.response,
            models: models,
            levels: levels,
            sparkline: sparkline,
            includeBreakdown: options.includeBreakdown,
            now: now,
            compatibilityDegraded: totalsResult.compatibilityDegraded
        )
    }

    /// Latest observation activity via Observations API v2, with a v3 legacy-path fallback.
    /// Returns the first observation's `startTime`, or `nil` when the list is empty.
    /// Throws on HTTP errors including 429 (caller applies rate-limit pause). Soft-callers may swallow non-429.
    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
        let baseURL = try HostURLNormalizer.normalize(host)
        let now = Date()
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
            return try ObservationsResponseDecoder.latestActivity(from: data)
        } catch {
            let mapped = AppError.map(error)
            guard case .notFound = mapped else { throw mapped }

            // Langfuse v3 has no field-pack selector. The decoder reads startTime
            // only and ignores every other response field; no body is logged.
            let legacyURL = try observationsURLWithQuery(
                HostURLNormalizer.legacyObservationsURL(host: baseURL),
                includeCoreFields: false,
                now: now
            )
            let data = try await performAuthenticatedGET(
                url: legacyURL,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout
            )
            return try ObservationsResponseDecoder.latestActivity(from: data)
        }
    }

    // MARK: - HTTP

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    /// Best-effort secondary metrics GET: success → decoded response; decode/HTTP soft errors → nil;
    /// rate-limited → failure with AppError.rateLimited (caller rethrows).
    private static func fetchOptionalMetrics(
        url: URL,
        publicKey: String,
        secretKey: String,
        timeout: TimeInterval,
        session: URLSession
    ) async -> Result<MetricsResponse?, Error> {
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
                return .success(decoded)
            } catch {
                // Soft-fail malformed secondary payloads.
                return .success(nil)
            }
        } catch {
            let mapped = AppError.map(error)
            if case .rateLimited = mapped {
                return .failure(mapped)
            }
            // Optional failure (timeout, 5xx, etc.).
            return .success(nil)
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
