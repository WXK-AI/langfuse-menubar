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
    /// Shorter timeout for best-effort secondary queries (models, levels).
    static let optionalTimeout: TimeInterval = 8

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
        do {
            let tData = try await performMetricsRequest(
                metricsURL: metricsURL,
                queryJSON: totalsQuery,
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
            let costData = try await performMetricsRequest(
                metricsURL: metricsURL,
                queryJSON: costOnlyQuery,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.primaryTimeout
            )
            totals = try MetricsResponseDecoder.decode(costData)
        }

        // Breakdown pack: two separate one-dimension queries (API cannot combine dimensions).
        // Fired together with async let only when includeBreakdown is true.
        let models: MetricsResponse?
        let levels: MetricsResponse?
        if options.includeBreakdown {
            let modelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.costByModelQuery(from: bounds.start, to: bounds.end)
            )
            let levelsQuery = try MetricsQueryBuilder.encodeToJSONString(
                MetricsQueryBuilder.countByLevelQuery(from: bounds.start, to: bounds.end)
            )
            async let modelsDataOptional: Data? = try? await performMetricsRequest(
                metricsURL: metricsURL,
                queryJSON: modelsQuery,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout
            )
            async let levelsDataOptional: Data? = try? await performMetricsRequest(
                metricsURL: metricsURL,
                queryJSON: levelsQuery,
                publicKey: publicKey,
                secretKey: secretKey,
                timeout: Self.optionalTimeout
            )
            let mData = await modelsDataOptional
            let lData = await levelsDataOptional
            if let mData {
                models = try? MetricsResponseDecoder.decode(mData)
            } else {
                models = nil
            }
            if let lData {
                levels = try? MetricsResponseDecoder.decode(lData)
            } else {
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
            now: now
        )
    }

    // MARK: - HTTP

    private func performMetricsRequest(
        metricsURL: URL,
        queryJSON: String,
        publicKey: String,
        secretKey: String,
        timeout: TimeInterval = LangfuseAPIClient.primaryTimeout
    ) async throws -> Data {
        var components = URLComponents(url: metricsURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "query", value: queryJSON)]
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build metrics URL with query.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        BasicAuthHeader.apply(to: &request, publicKey: publicKey, secretKey: secretKey)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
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
