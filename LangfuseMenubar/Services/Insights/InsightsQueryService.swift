import Foundation

/// Production `InsightsProviding` implementation. Computes snapshots from the
/// local store (aggregation, dedup, overlap already resolved in the ledger),
/// drives adapter refreshes, publishes through a revision-gated stream, and
/// reports honest connection/error state.
///
/// Network collection and SQLite access never run in view bodies: the UI sees
/// only immutable `InsightsSnapshot` values and the mockable protocol.
actor InsightsQueryService: InsightsProviding {
    private let store: InsightsStore
    private let registry: SourceRegistry
    private let adapters: [String: any InsightsAdapter]
    private let clock: AppClock

    private var revisionGate = QueryRevisionGate()
    private var continuations: [UUID: AsyncStream<InsightsSnapshot>.Continuation] = [:]
    private var lastServiceError: InsightsServiceError?
    /// Protects against concurrent refresh passes (coalescing).
    private var refreshInFlight = false

    init(
        store: InsightsStore,
        registry: SourceRegistry,
        adapters: [any InsightsAdapter] = [],
        clock: AppClock = SystemClock()
    ) {
        self.store = store
        self.registry = registry
        self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.sourceId, $0) })
        self.clock = clock
    }

    // MARK: - InsightsProviding

    func snapshot(for query: InsightsQuery, revision: UInt64) async throws -> InsightsSnapshot {
        // Validate and record the revision (older revisions never publish).
        do {
            try InsightsQuery.validate(query)
        } catch let error as InsightsContractError {
            throw InsightsServiceError.invalidQuery(error.errorDescription ?? "invalid query")
        }
        _ = revisionGate.accept(revision)
        return try await buildSnapshot(for: query, revision: revision)
    }

    func refresh(sourceIds: [String]?) async {
        let targets = sourceIds ?? Array(adapters.keys)
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { refreshInFlight = false }

        var failed: [String] = []
        var failureReason: String?
        let now = clock.now()

        for sourceId in targets {
            guard let adapter = adapters[sourceId] else { continue }
            guard adapter.isConfigured else { continue }
            let result = await adapter.refresh(now: now)
            if let registration = result.registration {
                await registry.update(registration)
            }
            if let failure = result.failure {
                failed.append(sourceId)
                if failureReason == nil {
                    failureReason = failure.errorDescription
                }
            }
        }

        if !failed.isEmpty {
            lastServiceError = .refreshFailed(
                sourceIds: failed,
                reason: failureReason ?? "unknown failure"
            )
        }
        // Recompute + publish for the latest query. The service does not
        // remember past queries; a refresh publishes nothing until the UI asks
        // again — observeSnapshots then delivers the next computed snapshot.
    }

    nonisolated func observeSnapshots() -> AsyncStream<InsightsSnapshot> {
        AsyncStream { continuation in
            Task { await self.addContinuation(continuation) }
        }
    }

    private func addContinuation(_ continuation: AsyncStream<InsightsSnapshot>.Continuation) {
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
    }

    func connectionStates() async -> [SourceRegistration] {
        await registry.all()
    }

    func beginConnectionFlow(sourceId: String) async {
        // Connection flows are user-started; the state change to authRequired
        // is immediate and honest, actual setup is surfaced by the UI through
        // the adapter's configuration surface.
        guard var registration = await registry.registration(sourceId: sourceId) else { return }
        guard registration.connectionState != .connected else { return }
        // Only connectors with a real flow in this build transition.
        let flowCapable = Self.builtInCatalog.first { $0.registration.sourceId == sourceId }?.connectionFlowAvailable ?? false
        guard flowCapable else { return }
        if registration.connectionState == .disconnected || registration.connectionState == .unsupported {
            registration.connectionState = .authRequired
            await registry.update(registration)
        }
    }

    func disconnect(sourceId: String, deleteLocalData: Bool) async throws {
        guard var registration = await registry.registration(sourceId: sourceId) else { return }
        registration.connectionState = .disconnected
        registration.lastSuccessAt = nil
        if deleteLocalData {
            try await store.deleteAllData(sourceId: sourceId)
            await registry.remove(sourceId: sourceId)
        } else {
            await registry.update(registration)
        }
    }

    func lastError() async -> InsightsServiceError? {
        lastServiceError
    }

    nonisolated static var builtInCatalog: [SourceRegistry.Descriptor] {
        SourceRegistry.builtInCatalog
    }

    // MARK: - Snapshot construction

    private func buildSnapshot(for query: InsightsQuery, revision: UInt64) async throws -> InsightsSnapshot {
        let now = clock.now()
        let allRegistrations = await registry.all()
        // Query filter: empty = all sources.
        let filter = Set(query.sourceIds)
        let selected = filter.isEmpty
            ? allRegistrations
            : allRegistrations.filter { filter.contains($0.sourceId) }
        let selectedIds = Set(selected.map(\.sourceId))

        let buckets = try await store.dayBuckets(
            sourceIds: selectedIds,
            fromDay: query.startDay,
            toDay: query.endDay
        )
        let days = UsageAggregator.buildDays(
            buckets: buckets,
            query: query,
            sources: selected,
            now: now
        )
        let cards = UsageAggregator.buildCards(days: days, query: query, sources: selected, now: now)
        let breakdowns = buildBreakdowns(days: days, query: query, buckets: buckets, sources: selected)
        let quotaAccounts = try await buildQuotaAccounts(now: now)
        let observations = buildObservations(days: days, query: query, sources: selected)

        let snapshot = InsightsSnapshot(
            schemaVersion: InsightsSnapshot.currentSchemaVersion,
            mode: .live,
            generatedAt: now,
            query: query,
            sources: selected.map { registration in
                InsightsSource(
                    id: registration.sourceId,
                    displayName: registration.displayName,
                    harnessId: registration.harness?.id,
                    providerId: registration.provider?.id,
                    accountId: registration.account?.id,
                    state: registration.connectionState,
                    capabilities: registration.capabilities,
                    collectionStartDay: registration.collectionStartDay,
                    lastSuccessAt: registration.lastSuccessAt,
                    overlapPolicy: registration.overlapPolicy,
                    coverageNote: registration.coverageNote
                )
            },
            cards: cards,
            heatmap: InsightsHeatmap(
                metric: query.metric.rawValue,
                unit: UsageAggregator.contractUnit(for: query.metric),
                timeZone: query.timeZone,
                days: days.heatmap
            ),
            trend: InsightsTrend(
                metric: query.metric.rawValue,
                unit: UsageAggregator.contractUnit(for: query.metric),
                days: days.trend
            ),
            breakdowns: breakdowns,
            quotaAccounts: quotaAccounts,
            insights: observations
        )

        // Self-check: the service must only ever publish contract-valid
        // snapshots. A decode-style failure here is a programming error and
        // surfaces visibly instead of rendering a wrong dashboard.
        do {
            try InsightsSnapshotCodec.validate(snapshot)
        } catch let error as InsightsContractError {
            throw InsightsServiceError.decodeFailed(error.errorDescription ?? "snapshot validation failed")
        }

        publish(snapshot, revision: revision)
        return snapshot
    }

    /// Attribution breakdown by tool/source for the query metric. Rows are a
    /// partition of the primary total, never additional usage.
    private func buildBreakdowns(
        days: UsageAggregator.AggregatedDays,
        query: InsightsQuery,
        buckets: [ProviderDayBucket],
        sources: [SourceRegistration]
    ) -> [UsageBreakdown] {
        let metricKey = UsageAggregator.metricKeyFor(query.metric)
        let primaries = sources.filter { $0.overlapPolicy == .primary }
        let filter = Set(query.sourceIds)

        var valueBySource: [String: Double] = [:]
        for bucket in buckets {
            if !filter.isEmpty, !filter.contains(bucket.sourceId) { continue }
            guard let registration = sources.first(where: { $0.sourceId == bucket.sourceId }),
                  registration.overlapPolicy == .primary,
                  let value = bucket.metrics[metricKey]?.value else { continue }
            valueBySource[bucket.sourceId, default: 0] += value
        }

        let anyData = !days.heatmap.allSatisfy { $0.coverage == .unavailable }
        let rows = primaries.map { registration in
            UsageBreakdown.Row(
                id: registration.sourceId,
                name: registration.displayName,
                value: anyData ? valueBySource[registration.sourceId] : nil,
                sourceIds: [registration.sourceId]
            )
        }
        .sorted { ($0.value ?? -1) > ($1.value ?? -1) }

        return [
            UsageBreakdown(
                id: "tools",
                title: "By tool",
                metric: query.metric.rawValue,
                unit: UsageAggregator.contractUnit(for: query.metric),
                coverage: days.heatmap.allSatisfy { $0.coverage == .complete } ? .complete : .partial,
                rows: rows
            )
        ]
    }

    /// Map stored account-scoped quota state to contract accounts.
    private func buildQuotaAccounts(now: Date) async throws -> [InsightsQuotaAccount] {
        let states = try await store.quotaAccounts(now: now)
        return states.map { state in
            InsightsQuotaAccount(
                accountId: state.account.id,
                providerId: state.account.providerId,
                displayName: state.account.displayName,
                planName: state.account.planName,
                bucketScopeId: state.bucketScopeId,
                sourceId: state.observingSourceId,
                state: state.state,
                origin: state.origin,
                observedAt: state.observedAt,
                staleAfter: state.staleAfter,
                windows: state.windows.map { window in
                    InsightsQuotaWindow(
                        id: window.id,
                        label: window.label,
                        durationMinutes: window.durationMinutes,
                        usedPercent: window.usedPercent,
                        resetAt: window.resetAt
                    )
                }
            )
        }
    }

    /// Evidence-based observations (measured vs estimated, tied to sources).
    private func buildObservations(
        days: UsageAggregator.AggregatedDays,
        query: InsightsQuery,
        sources: [SourceRegistration]
    ) -> [InsightsObservation] {
        var observations: [InsightsObservation] = []
        if !days.unresolvedSourceIds.isEmpty {
            let names = sources
                .filter { days.unresolvedSourceIds.contains($0.sourceId) }
                .map(\.displayName)
                .sorted()
                .joined(separator: ", ")
            observations.append(InsightsObservation(
                id: "unresolved_overlap",
                title: "Overlapping usage not combined",
                detail: "\(names) may describe requests already counted by another source; their data is excluded from totals until overlap is resolved.",
                basis: .observed,
                sourceIds: days.unresolvedSourceIds.sorted()
            ))
        }
        if !days.supplementalSourceIds.isEmpty {
            observations.append(InsightsObservation(
                id: "supplemental_attribution",
                title: "Supplemental attribution available",
                detail: "Instrumentation data is available as attribution only and never added to the authoritative totals.",
                basis: .observed,
                sourceIds: days.supplementalSourceIds.sorted()
            ))
        }
        return observations
    }

    // MARK: - Publication

    private func publish(_ snapshot: InsightsSnapshot, revision: UInt64) {
        // Only the latest revision publishes: a slow earlier filter response
        // can never replace a newer one.
        guard revisionGate.current == revision else { return }
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
