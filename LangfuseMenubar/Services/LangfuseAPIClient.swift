import Foundation

/// Options controlling which Metrics API queries a single fetch issues.
struct MetricsFetchOptions: Sendable, Equatable {
    /// When true, also run the breakdown pack (cost-by-model + count-by-level).
    /// Langfuse Metrics API v2 allows one dimensions set per query, so breakdown
    /// still needs two HTTP requests (models + levels), fired together when due.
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
        let metricsURL = HostURLNormalizer.metricsURL(host: baseURL)
        let bounds = DateRangeCalculator.localDayBounds(now: now)

        let totalsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.dailyTotalsQuery(from: bounds.start, to: bounds.end)
        )

        // Totals first so a 429/error does not spend breakdown quota.
        let totals: MetricsResponse
        var compatibilityDegraded = false
        do {
            let tData = try await performAuthenticatedGET(
                url: try metricsURLWithQuery(metricsURL, queryJSON: totalsQuery),
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.primaryTimeout
            )
            totals = try MetricsResponseDecoder.decode(tData)
        } catch {
            let mapped = AppError.map(error)
            guard case .httpStatus(400, _) = mapped else { throw mapped }
            // On 400 from multi-metric (older self-hosted), fall back once to cost-only.
            let costOnlyQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.todayCostQuery(from: bounds.start, to: bounds.end)
            )
            let costData = try await performAuthenticatedGET(
                url: try metricsURLWithQuery(metricsURL, queryJSON: costOnlyQuery),
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.primaryTimeout
            )
            totals = try MetricsResponseDecoder.decode(costData)
            compatibilityDegraded = true
        }

        // Breakdown pack: two separate one-dimension queries (API cannot combine dimensions).
        // Fired together with async let only when includeBreakdown is true.
        // Secondary 429s are rethrown so AppModel can pause metrics; other errors stay optional.
        let models: MetricsResponse?
        let levels: MetricsResponse?
        if options.includeBreakdown {
            let modelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.costByModelQuery(from: bounds.start, to: bounds.end)
            )
            let levelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.countByLevelQuery(from: bounds.start, to: bounds.end)
            )

            let modelsURL = try metricsURLWithQuery(metricsURL, queryJSON: modelsQuery)
            let levelsURL = try metricsURLWithQuery(metricsURL, queryJSON: levelsQuery)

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

            let mRes = await modelsResult
            let lRes = await levelsResult

            // Prefer rethrowing rate limits from either secondary query.
            if case .failure(let error) = mRes, case .rateLimited = AppError.map(error) {
                throw AppError.map(error)
            }
            if case .failure(let error) = lRes, case .rateLimited = AppError.map(error) {
                throw AppError.map(error)
            }

            switch mRes {
            case .success(let value):
                models = value
            case .failure:
                models = nil
            }
            switch lRes {
            case .success(let value):
                levels = value
            case .failure:
                levels = nil
            }
        } else {
            models = nil
            levels = nil
        }

        return DailyMetricsAssembler.assemble(
            totals: totals,
            models: models,
            levels: levels,
            includeBreakdown: options.includeBreakdown,
            now: now,
            compatibilityDegraded: compatibilityDegraded
        )
    }

    /// Latest observation activity via Observations API v2: `fields=core&limit=1` plus a 7-day window.
    /// Returns the first observation's `startTime`, or `nil` when the list is empty.
    /// Throws on HTTP errors including 429 (caller applies rate-limit pause). Soft-callers may swallow non-429.
    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
        let baseURL = try HostURLNormalizer.normalize(host)
        let observationsURL = HostURLNormalizer.observationsURL(host: baseURL)
        var components = URLComponents(url: observationsURL, resolvingAgainstBaseURL: false)
        let now = Date()
        let from = now.addingTimeInterval(-Self.activityLookback)
        let isoFormatter = Self.iso8601Formatter
        // Hard privacy rule: fields must be exactly "core"; limit must be 1.
        // Bound the window so empty hosts do not scan unbounded history.
        components?.queryItems = [
            URLQueryItem(name: "fields", value: "core"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "fromStartTime", value: isoFormatter.string(from: from)),
            URLQueryItem(name: "toStartTime", value: isoFormatter.string(from: now)),
        ]
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build observations URL.")
        }

        let data = try await performAuthenticatedGET(
            url: url,
            publicKey: publicKey,
            secretKey: secretKey,
            timeout: Self.optionalTimeout
        )
        return try ObservationsResponseDecoder.latestActivity(from: data)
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

    private func metricsURLWithQuery(_ metricsURL: URL, queryJSON: String) throws -> URL {
        var components = URLComponents(url: metricsURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "query", value: queryJSON)]
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build metrics URL with query.")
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
