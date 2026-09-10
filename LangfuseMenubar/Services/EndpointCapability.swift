import Foundation

/// Last known server capability for one endpoint shape, cached per connection
/// context so an old server is not rediscovered on every fetch.
struct EndpointCapability: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        /// `/api/public/v2/metrics` (multi-metric queries).
        case metricsV2
        /// `/api/public/metrics` legacy path (self-hosted v3).
        case metricsLegacy
        /// `/api/public/v2/observations` with `fields=core` support.
        case observationsV2Core
    }

    enum Status: Equatable, Sendable {
        case unknown
        case supported(since: Date)
        /// The server answered 404; re-probe no earlier than `retryAfter`.
        case unsupported(retryAfter: Date)
    }

    var status: Status

    static let unknown = EndpointCapability(status: .unknown)

    /// How long a 404 verdict suppresses probing the same endpoint.
    static let unsupportedProbeInterval: TimeInterval = 6 * 3600

    /// Whether the caller may use this endpoint without a probe first.
    func isUsable(at now: Date) -> Bool {
        switch status {
        case .supported:
            return true
        case .unknown, .unsupported:
            return false
        }
    }

    /// Whether a probe of this endpoint is allowed at `now`.
    func shouldProbe(at now: Date) -> Bool {
        switch status {
        case .unknown:
            return true
        case .supported:
            return false
        case .unsupported(let retryAfter):
            return now >= retryAfter
        }
    }
}

/// Session-scoped, per-context capability cache. Persisted nowhere; a restart
/// simply re-probes once.
final class CapabilityCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: EndpointCapability] = [:]

    private func key(_ kind: EndpointCapability.Kind, context: QueryContext) -> String {
        "\(kind.rawValue)|\(context.connectionID.uuidString)|\(context.normalizedHost)|\(context.publicKey)"
    }

    func capability(_ kind: EndpointCapability.Kind, for context: QueryContext) -> EndpointCapability {
        lock.lock()
        defer { lock.unlock() }
        return entries[key(kind, context: context)] ?? .unknown
    }

    func markSupported(_ kind: EndpointCapability.Kind, for context: QueryContext, at date: Date) {
        lock.lock()
        defer { lock.unlock() }
        entries[key(kind, context: context)] = EndpointCapability(status: .supported(since: date))
    }

    func markUnsupported(_ kind: EndpointCapability.Kind, for context: QueryContext, at date: Date) {
        lock.lock()
        defer { lock.unlock() }
        let retry = date.addingTimeInterval(EndpointCapability.unsupportedProbeInterval)
        entries[key(kind, context: context)] = EndpointCapability(status: .unsupported(retryAfter: retry))
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
    }
}
