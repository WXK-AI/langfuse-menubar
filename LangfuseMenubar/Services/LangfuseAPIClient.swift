import Foundation

protocol LangfuseAPIClienting: Sendable {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws
    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date
    ) async throws -> DailyMetrics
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

    func testConnection(host: String, publicKey: String, secretKey: String) async throws {
        // Same primary path as production refresh (daily totals query).
        _ = try await fetchDailyMetrics(
            host: host,
            publicKey: publicKey,
            secretKey: secretKey,
            now: Date()
        )
    }

    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date = Date()
    ) async throws -> DailyMetrics {
        let baseURL = try HostURLNormalizer.normalize(host)
        let metricsURL = HostURLNormalizer.metricsURL(host: baseURL)
        let bounds = DateRangeCalculator.localDayBounds(now: now)

        let totalsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.dailyTotalsQuery(from: bounds.start, to: bounds.end)
        )
        let modelsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.costByModelQuery(from: bounds.start, to: bounds.end)
        )
        let levelsQuery = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.countByLevelQuery(from: bounds.start, to: bounds.end)
        )

        // Models + levels are best-effort (shorter timeout); failure → nil → empty/partial pack.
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

        // Totals are required. On 400 from multi-metric (older self-hosted), fall back once
        // to cost-only so the menubar cost still works.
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

        let mData = await modelsDataOptional
        let lData = await levelsDataOptional

        let models: MetricsResponse?
        if let mData {
            models = try? MetricsResponseDecoder.decode(mData)
        } else {
            models = nil
        }

        let levels: MetricsResponse?
        if let lData {
            levels = try? MetricsResponseDecoder.decode(lData)
        } else {
            levels = nil
        }

        return DailyMetricsAssembler.assemble(totals: totals, models: models, levels: levels)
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
            // Do not include body content that might leak internals; map status only.
            throw AppError.mapHTTP(statusCode: http.statusCode)
        }

        return data
    }
}
