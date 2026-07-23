import Foundation

/// Non-secret preferences. Secrets never go here.
protocol SettingsStoreing: AnyObject {
    var displayName: String { get set }
    var hostString: String { get set }
    var publicKey: String { get set }
    var connectionId: UUID { get set }
    var hasCompletedOnboarding: Bool { get set }
    var menuBarMetric: MenuBarMetric { get set }
    var refreshInterval: RefreshInterval { get set }
}

final class SettingsStore: SettingsStoreing, @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix = "langfuse.menubar."

    enum Key {
        static let displayName = "displayName"
        static let hostString = "hostString"
        static let publicKey = "publicKey"
        static let connectionId = "connectionId"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let menuBarMetric = "menuBarMetric"
        static let refreshInterval = "refreshInterval"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ name: String) -> String { prefix + name }

    var displayName: String {
        get { defaults.string(forKey: key(Key.displayName)) ?? "Langfuse" }
        set { defaults.set(newValue, forKey: key(Key.displayName)) }
    }

    var hostString: String {
        get { defaults.string(forKey: key(Key.hostString)) ?? "https://cloud.langfuse.com" }
        set { defaults.set(newValue, forKey: key(Key.hostString)) }
    }

    var publicKey: String {
        get { defaults.string(forKey: key(Key.publicKey)) ?? "" }
        set { defaults.set(newValue, forKey: key(Key.publicKey)) }
    }

    var connectionId: UUID {
        get {
            if let raw = defaults.string(forKey: key(Key.connectionId)),
               let id = UUID(uuidString: raw) {
                return id
            }
            let id = UUID()
            defaults.set(id.uuidString, forKey: key(Key.connectionId))
            return id
        }
        set { defaults.set(newValue.uuidString, forKey: key(Key.connectionId)) }
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: key(Key.hasCompletedOnboarding)) }
        set { defaults.set(newValue, forKey: key(Key.hasCompletedOnboarding)) }
    }

    var menuBarMetric: MenuBarMetric {
        get {
            if let raw = defaults.string(forKey: key(Key.menuBarMetric)),
               let metric = MenuBarMetric(rawValue: raw) {
                return metric
            }
            return .cost
        }
        set { defaults.set(newValue.rawValue, forKey: key(Key.menuBarMetric)) }
    }

    var refreshInterval: RefreshInterval {
        get {
            let minutes = defaults.object(forKey: key(Key.refreshInterval)) as? Int
            if let minutes, let interval = RefreshInterval(rawValue: minutes) {
                return interval
            }
            // Default 30 minutes when unset — ~72 totals requests/day at default cadence.
            return .default
        }
        set { defaults.set(newValue.rawValue, forKey: key(Key.refreshInterval)) }
    }

    func loadConnection() -> ConnectionConfig {
        ConnectionConfig(
            id: connectionId,
            displayName: displayName,
            hostString: hostString,
            publicKey: publicKey
        )
    }

    func saveConnection(_ config: ConnectionConfig) {
        connectionId = config.id
        displayName = config.displayName
        hostString = config.hostString
        publicKey = config.publicKey
    }
}
