import Foundation

#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Alert kinds

/// Native notification kinds for optional health-threshold breaches.
enum ThresholdAlert: String, Sendable, CaseIterable, Comparable {
    case cost
    case p95Latency
    case errorRate

    static func < (lhs: ThresholdAlert, rhs: ThresholdAlert) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Stable local-notification identifier (`langfuse.threshold.<case>`).
    var notificationIdentifier: String {
        "langfuse.threshold.\(rawValue)"
    }
}

// MARK: - Protocol (mockable)

/// Delivers local macOS notifications for threshold breaches. Never include secrets in content.
protocol ThresholdNotifying: Sendable {
    /// Request alert+sound authorization once; returns whether posting is allowed.
    func requestAuthorizationIfNeeded() async -> Bool
    /// Re-read the live authorization, bypassing any cached answer (e.g. when the
    /// app re-activates or the user re-enables notifications), so a change made
    /// in System Settings is observed without a restart.
    func reconcileAuthorization() async -> Bool
    /// Post (or replace) a local notification for `alert`.
    func postAlert(_ alert: ThresholdAlert, title: String, body: String) async
    /// Remove delivered + pending notifications for recovered alerts.
    func clearAlerts(_ alerts: [ThresholdAlert]) async
}

// MARK: - Live UNUserNotificationCenter wrapper

#if os(macOS) && canImport(UserNotifications)

/// Live notifier wrapping `UNUserNotificationCenter`. Local notifications only (no push/APS).
///
/// All UserNotifications work is hopped onto the main actor so Swift 6 strict concurrency
/// stays clean when AppModel (MainActor) awaits this Sendable service off/on the main actor.
final class UserNotificationsThresholdNotifier: ThresholdNotifying, @unchecked Sendable {
    private let lock = NSLock()
    /// Cached grant/deny after first check or request. `nil` = not yet resolved this process.
    private var cachedGranted: Bool?

    init() {}

    func requestAuthorizationIfNeeded() async -> Bool {
        if let cached = withLock({ cachedGranted }) {
            return cached
        }

        let granted = await Self.resolveAuthorization()
        withLock { cachedGranted = granted }
        return granted
    }

    func reconcileAuthorization() async -> Bool {
        let granted = await Self.resolveAuthorization()
        withLock { cachedGranted = granted }
        return granted
    }

    func postAlert(_ alert: ThresholdAlert, title: String, body: String) async {
        await Self.deliver(alert: alert, title: title, body: body)
    }

    func clearAlerts(_ alerts: [ThresholdAlert]) async {
        guard !alerts.isEmpty else { return }
        let ids = alerts.map(\.notificationIdentifier)
        await Self.remove(identifiers: ids)
    }

    // MARK: Main-actor UN hops

    @MainActor
    private static func resolveAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    @MainActor
    private static func deliver(alert: ThresholdAlert, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: alert.notificationIdentifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        )
        // Fail soft — denied auth or delivery errors must never crash the agent.
        try? await UNUserNotificationCenter.current().add(request)
    }

    @MainActor
    private static func remove(identifiers: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

#else

/// Compile-time stub when UserNotifications / macOS are unavailable.
struct NoOpThresholdNotifier: ThresholdNotifying {
    func requestAuthorizationIfNeeded() async -> Bool { false }
    func reconcileAuthorization() async -> Bool { false }
    func postAlert(_ alert: ThresholdAlert, title: String, body: String) async {}
    func clearAlerts(_ alerts: [ThresholdAlert]) async {}
}

#endif
