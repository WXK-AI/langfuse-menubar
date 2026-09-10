import Foundation

/// Langfuse Insights adapter: bridges the existing (fixed) Langfuse metrics
/// client into the Insights ledger. Each refresh fetches the current
/// reporting day's sections and writes one day bucket — tokens, requests,
/// and observed API cost with their distinct bases preserved. Langfuse is an
/// instrumentation source: its policy is supplemental by default so it never
/// double-counts usage a harness already recorded.
///
/// History beyond the current day comes from locally cached buckets — this
/// adapter does not issue one request per heatmap day.
final class LangfuseInsightsAdapter: InsightsAdapter {
    let sourceId = "langfuse.primary"

    private let api: any LangfuseAPIClienting
    private let store: InsightsStore
    private let clock: AppClock
    /// Supplies the active connection's parameters; nil when disconnected.
    private let connectionProvider: @Sendable () -> LangfuseConnectionSnapshot?

    struct LangfuseConnectionSnapshot: Sendable {
        var host: String
        var publicKey: String
        var secretKey: String
    }

    init(
        api: any LangfuseAPIClienting,
        store: InsightsStore,
        clock: AppClock = SystemClock(),
        connectionProvider: @escaping @Sendable () -> LangfuseConnectionSnapshot?
    ) {
        self.api = api
        self.store = store
        self.clock = clock
        self.connectionProvider = connectionProvider
    }

    var isConfigured: Bool {
        connectionProvider() != nil
    }

    func refresh(now: Date) async -> AdapterRefreshResult {
        guard let connection = connectionProvider() else {
            return AdapterRefreshResult(
                wroteData: false,
                failure: nil,
                registration: nil // disconnected, not an error
            )
        }

        let dayBounds = DateRangeCalculator.localDayBounds(now: now)
        let context = QueryContext(
            connectionID: UUID(), // transient per-day query context; the adapter only needs day bounds
            normalizedHost: connection.host,
            publicKey: connection.publicKey,
            timeZoneIdentifier: Calendar.current.timeZone.identifier,
            dayStart: dayBounds.start,
            dayEnd: dayBounds.end,
            credentialRevision: 0
        )

        do {
            let result = try await api.fetchMetricsSections(
                host: connection.host,
                publicKey: connection.publicKey,
                secretKey: connection.secretKey,
                context: context,
                sections: [.totals],
                now: now,
                capabilities: nil
            )
            return await apply(result: result, now: now, dayBounds: dayBounds)
        } catch {
            let mapped = AppError.map(error)
            var registration = baseRegistration()
            switch mapped {
            case .cancelled:
                return AdapterRefreshResult(wroteData: false, failure: nil, registration: nil)
            case .offline:
                registration.connectionState = .offline
            case .rateLimited:
                registration.connectionState = .stale
            case .unauthorized, .forbidden:
                registration.connectionState = .authRequired
            default:
                registration.connectionState = .stale
            }
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: mapped.errorDescription ?? "refresh failed"),
                registration: registration
            )
        }
    }

    private func apply(result: SectionedFetchResult, now: Date, dayBounds: (start: Date, end: Date)) async -> AdapterRefreshResult {
        guard let totals = result.totals else {
            var registration = baseRegistration()
            registration.connectionState = .stale
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: "Totals unavailable"),
                registration: registration
            )
        }

        // Reporting-day label in the app's reporting timezone.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: now)

        var metrics: [UsageMetricKey: UsageMeasure] = [:]
        func put(_ key: UsageMetricKey, _ value: Double?, unit: UsageUnit, basis: UsageBasis) {
            metrics[key] = UsageMeasure(
                value: value,
                unit: unit,
                basis: basis,
                coverage: .complete,
                sourceId: sourceId,
                harnessId: nil,
                providerId: nil,
                accountId: nil,
                scopeStart: now,
                scopeEnd: now.addingTimeInterval(86_400),
                bucketTimeZoneIdentifier: Calendar.current.timeZone.identifier,
                observedAt: now
            )
        }
        put(.totalTokens, totals.totalTokens, unit: .tokens, basis: .observed)
        put(.requests, totals.observationCount, unit: .requests, basis: .observed)
        // Observed API cost (Langfuse-reported cost); never an invoice and
        // never subscription allowance.
        put(.apiCost, totals.totalCost, unit: .USD, basis: .observedApiCost)

        let bucket = ProviderDayBucket(
            sourceId: sourceId,
            accountId: nil,
            day: day,
            bucketStart: dayBounds.start,
            bucketEnd: dayBounds.end,
            bucketTimeZone: Calendar.current.timeZone.identifier,
            metrics: metrics,
            revision: 1
        )
        do {
            try await store.upsertDayBucket(bucket, now: now)
        } catch {
            return AdapterRefreshResult(
                wroteData: false,
                failure: .refreshFailed(sourceIds: [sourceId], reason: "Local store write failed"),
                registration: nil
            )
        }

        var registration = baseRegistration()
        registration.connectionState = .collecting
        registration.lastSuccessAt = now
        registration.collectionStartDay = registration.collectionStartDay ?? day
        return AdapterRefreshResult(wroteData: true, failure: nil, registration: registration)
    }

    private func baseRegistration() -> SourceRegistration {
        SourceRegistration(
            sourceId: sourceId,
            displayName: "Langfuse",
            harness: HarnessIdentity.langfuse,
            provider: nil,
            account: nil,
            connectionState: .disconnected,
            capabilities: [.tokenHistory, .requestHistory, .apiCost, .modelBreakdown],
            overlapPolicy: .supplemental,
            collectionStartDay: nil,
            lastSuccessAt: nil,
            coverageNote: "Instrumentation source; may observe requests already recorded by a harness."
        )
    }
}
