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
    var currencyDisplayStyle: CurrencyDisplayStyle { get set }
    /// Absolute USD daily cost warning; `nil` = disabled.
    var dailyCostWarning: Double? { get set }
    /// P95 latency warning in milliseconds; `nil` = disabled.
    var p95LatencyWarningMs: Double? { get set }
    /// Error-rate warning as a **fraction** in `0...1` (UI edits as percent 0–100); `nil` = disabled.
    var errorRateWarning: Double? { get set }
    /// User intent for SMAppService launch-at-login (reconciled on launch).
    var launchAtLoginDesired: Bool { get set }
    /// When true, post local macOS notifications on threshold breach edges. Default on.
    var thresholdNotificationsEnabled: Bool { get set }
    /// Request-budget preset driving per-section cadences.
    var requestBudget: RequestBudgetPreset { get set }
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
        static let currencyDisplayStyle = "currencyDisplayStyle"
        static let dailyCostWarning = "dailyCostWarning"
        static let p95LatencyWarningMs = "p95LatencyWarningMs"
        static let errorRateWarning = "errorRateWarning"
        static let launchAtLoginDesired = "launchAtLoginDesired"
        static let thresholdNotificationsEnabled = "thresholdNotificationsEnabled"
        static let requestBudget = "requestBudget"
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
            // Default 30 minutes when unset — ~48 totals + ~12 breakdown Metrics-v2 requests/day.
            return .default
        }
        set { defaults.set(newValue.rawValue, forKey: key(Key.refreshInterval)) }
    }

    var currencyDisplayStyle: CurrencyDisplayStyle {
        get {
            if let raw = defaults.string(forKey: key(Key.currencyDisplayStyle)),
               let style = CurrencyDisplayStyle(rawValue: raw) {
                return style
            }
            return .symbol
        }
        set { defaults.set(newValue.rawValue, forKey: key(Key.currencyDisplayStyle)) }
    }

    /// Absolute USD daily cost warning; `nil` = disabled (empty field in Settings).
    var dailyCostWarning: Double? {
        get { optionalDouble(for: Key.dailyCostWarning) }
        set { setOptionalDouble(newValue, for: Key.dailyCostWarning) }
    }

    /// P95 latency warning in milliseconds; `nil` = disabled.
    var p95LatencyWarningMs: Double? {
        get { optionalDouble(for: Key.p95LatencyWarningMs) }
        set { setOptionalDouble(newValue, for: Key.p95LatencyWarningMs) }
    }

    /// Error-rate warning stored as a **fraction** `0...1` (e.g. `0.05` = 5%). `nil` = disabled.
    var errorRateWarning: Double? {
        get { optionalDouble(for: Key.errorRateWarning) }
        set { setOptionalDouble(newValue, for: Key.errorRateWarning) }
    }

    /// User intent for launch at login via `SMAppService.mainApp`. Default `false`.
    var launchAtLoginDesired: Bool {
        get { defaults.bool(forKey: key(Key.launchAtLoginDesired)) }
        set { defaults.set(newValue, forKey: key(Key.launchAtLoginDesired)) }
    }

    /// Local threshold-breach notifications. Default **on** when the key is unset.
    var thresholdNotificationsEnabled: Bool {
        get {
            // object-exists check so "missing" stays default true (bool(forKey:) would be false).
            guard defaults.object(forKey: key(Key.thresholdNotificationsEnabled)) != nil else {
                return true
            }
            return defaults.bool(forKey: key(Key.thresholdNotificationsEnabled))
        }
        set { defaults.set(newValue, forKey: key(Key.thresholdNotificationsEnabled)) }
    }

    /// Request-budget preset. Default `conservative` (30 min totals / 6 h breakdown).
    var requestBudget: RequestBudgetPreset {
        get {
            if let raw = defaults.string(forKey: key(Key.requestBudget)),
               let preset = RequestBudgetPreset(rawValue: raw) {
                return preset
            }
            return .conservative
        }
        set { defaults.set(newValue.rawValue, forKey: key(Key.requestBudget)) }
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

    // MARK: - Optional Double helpers

    private func optionalDouble(for name: String) -> Double? {
        guard defaults.object(forKey: key(name)) != nil else { return nil }
        return defaults.double(forKey: key(name))
    }

    private func setOptionalDouble(_ value: Double?, for name: String) {
        if let value {
            defaults.set(value, forKey: key(name))
        } else {
            defaults.removeObject(forKey: key(name))
        }
    }
}
