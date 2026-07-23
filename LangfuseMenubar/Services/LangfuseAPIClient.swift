import Foundation

protocol LangfuseAPIClienting: Sendable {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws
    func fetchTodayCost(host: String, publicKey: String, secretKey: String, now: Date) async throws -> Double?
}

struct LangfuseAPIClient: LangfuseAPIClienting, Sendable {
    private let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    func testConnection(host: String, publicKey: String, secretKey: String) async throws {
        // Minimal metrics query over today's window — same path as production cost fetch.
        _ = try await fetchTodayCost(host: host, publicKey: publicKey, secretKey: secretKey, now: Date())
    }

    func fetchTodayCost(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date = Date()
    ) async throws -> Double? {
        let baseURL = try HostURLNormalizer.normalize(host)
        let metricsURL = HostURLNormalizer.metricsURL(host: baseURL)
        let bounds = DateRangeCalculator.localDayBounds(now: now)
        let queryJSON = try MetricsQueryBuilder.todayCostQueryJSONString(from: bounds.start, to: bounds.end)

        var components = URLComponents(url: metricsURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "query", value: queryJSON)]
        guard let url = components?.url else {
            throw AppError.invalidHost("Could not build metrics URL with query.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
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

        return try MetricsResponseDecoder.extractTodayCost(from: data)
    }
}
