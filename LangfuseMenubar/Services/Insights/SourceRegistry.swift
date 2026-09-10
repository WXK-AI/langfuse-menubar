import Foundation

/// Stable source catalog: which connectors exist (including explicitly
/// unsupported/planned ones), their identity model, connection state, and
/// capabilities. Backed by the InsightsStore so the catalog survives restarts;
/// in-memory updates are optimistic and persisted on change.
///
/// The catalog is *stable*: a source's presence does not depend on the current
/// query filter or on its data being available. Unsupported connectors are
/// listed honestly with `.unsupported` states rather than omitted.
actor SourceRegistry {
    private let store: InsightsStore
    private var registrations: [String: SourceRegistration] = [:]
    private var inMemoryOrder: [String] = []

    /// - Parameters:
    ///   - store: backing store for persistence of updates.
    ///   - persisted: registrations loaded from the store by the (async)
    ///     caller; presented first so persisted state wins over defaults.
    init(store: InsightsStore, persisted: [SourceRegistration] = []) {
        self.store = store
        for registration in persisted {
            registrations[registration.sourceId] = registration
        }
        // Present built-ins that have no persisted state yet (defaults,
        // never advertised as connected).
        for descriptor in Self.builtInCatalog where registrations[descriptor.registration.sourceId] == nil {
            registrations[descriptor.registration.sourceId] = descriptor.registration
        }
    }

    /// Convenience async constructor: loads persisted registrations from the
    /// store, then builds the registry.
    static func load(store: InsightsStore) async -> SourceRegistry {
        let persisted = (try? await store.sources()) ?? []
        return SourceRegistry(store: store, persisted: persisted)
    }

    /// A built-in connector description.
    struct Descriptor {
        var registration: SourceRegistration
        /// One-line setup description for connection UIs (Kimi renders).
        var setupHint: String
        /// True when a connection flow exists in this build.
        var connectionFlowAvailable: Bool
    }

    /// The researched platform catalog (docs/insights/PLATFORM_SUPPORT.md).
    /// Capability claims are conservative: a connector is `connected`-capable
    /// only when the user configures it; unverified integrations stay
    /// `.unsupported` and are never marketed as connected.
    nonisolated static var builtInCatalog: [Descriptor] {
        [
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "langfuse.primary",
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
                ),
                setupHint: "Uses the existing Langfuse connection from Settings.",
                connectionFlowAvailable: true
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "codex.app-server",
                    displayName: "Codex",
                    harness: HarnessIdentity.codex,
                    provider: ProviderIdentity.openai,
                    account: nil,
                    connectionState: .disconnected,
                    capabilities: [.tokenHistory, .quotaWindows],
                    overlapPolicy: .primary,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: nil
                ),
                setupHint: "Connects to your local Codex App Server (account usage and rate limits; read-only).",
                connectionFlowAvailable: true
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "claude-code.status-line",
                    displayName: "Claude Code",
                    harness: HarnessIdentity.claudeCode,
                    provider: ProviderIdentity.anthropic,
                    account: nil,
                    connectionState: .disconnected,
                    capabilities: [.quotaWindows],
                    overlapPolicy: .primary,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: "Quota windows are last-observed in supported sessions; absent fields are unavailable."
                ),
                setupHint: "Reads rate limits from a metrics-only status-line bridge you configure.",
                connectionFlowAvailable: false
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "kimi-code.local",
                    displayName: "Kimi Code",
                    harness: HarnessIdentity.kimiCode,
                    provider: ProviderIdentity.moonshot,
                    account: nil,
                    connectionState: .disconnected,
                    capabilities: [.quotaWindows],
                    overlapPolicy: .primary,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: nil
                ),
                setupHint: "Connects to your authenticated local Kimi Web server (loopback only; usage route only).",
                connectionFlowAvailable: true
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "zcode.planned",
                    displayName: "ZCode",
                    harness: HarnessIdentity.zcode,
                    provider: ProviderIdentity.zai,
                    account: nil,
                    connectionState: .unsupported,
                    capabilities: [],
                    overlapPolicy: .unresolved,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: "Planned. No supported external interface is established; nothing is scraped or inferred."
                ),
                setupHint: "No supported external API yet; visit the official usage page.",
                connectionFlowAvailable: false
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "pi.opt-in-import",
                    displayName: "Pi",
                    harness: HarnessIdentity.pi,
                    provider: nil,
                    account: nil,
                    connectionState: .unsupported,
                    capabilities: [],
                    overlapPolicy: .unresolved,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: "Opt-in session import is planned; selected-roots only, with content disclosure."
                ),
                setupHint: "Planned opt-in history import.",
                connectionFlowAvailable: false
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "omp.opt-in-import",
                    displayName: "Oh My Pi",
                    harness: HarnessIdentity.omp,
                    provider: nil,
                    account: nil,
                    connectionState: .unsupported,
                    capabilities: [],
                    overlapPolicy: .unresolved,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: "Opt-in session import / optional broker are planned."
                ),
                setupHint: "Planned opt-in history import.",
                connectionFlowAvailable: false
            ),
            Descriptor(
                registration: SourceRegistration(
                    sourceId: "dsh.opt-in-import",
                    displayName: "DeepSeek Harness",
                    harness: HarnessIdentity.dsh,
                    provider: ProviderIdentity.deepseek,
                    account: nil,
                    connectionState: .unsupported,
                    capabilities: [],
                    overlapPolicy: .unresolved,
                    collectionStartDay: nil,
                    lastSuccessAt: nil,
                    coverageNote: "Explicit persistence-root export is planned."
                ),
                setupHint: "Planned opt-in export-root import.",
                connectionFlowAvailable: false
            ),
        ]
    }

    /// All registrations in catalog order (built-ins first, then dynamic).
    func all() -> [SourceRegistration] {
        let builtInIds = Self.builtInCatalog.map(\.registration.sourceId)
        var result: [SourceRegistration] = []
        for id in builtInIds {
            if let r = registrations[id] { result.append(r) }
        }
        for id in inMemoryOrder where !builtInIds.contains(id) {
            if let r = registrations[id] { result.append(r) }
        }
        for id in registrations.keys where !result.contains(where: { $0.sourceId == id }) {
            if let r = registrations[id] { result.append(r) }
        }
        return result
    }

    func registration(sourceId: String) -> SourceRegistration? {
        registrations[sourceId]
    }

    /// Persist a registration change (state transitions, identity, success).
    func update(_ registration: SourceRegistration) async {
        registrations[registration.sourceId] = registration
        if !inMemoryOrder.contains(registration.sourceId) {
            inMemoryOrder.append(registration.sourceId)
        }
        try? await store.upsertSource(registration, now: Date())
    }

    /// Remove a source's registration (and, via the store, its data).
    func remove(sourceId: String) async {
        registrations.removeValue(forKey: sourceId)
        inMemoryOrder.removeAll { $0 == sourceId }
        try? await store.deleteAllData(sourceId: sourceId)
    }
}
