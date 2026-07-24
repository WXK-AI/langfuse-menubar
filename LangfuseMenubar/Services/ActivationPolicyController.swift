import AppKit

/// Applies Dock / activation policy without talking to `NSApp` directly (test seams).
@MainActor
protocol ActivationPolicyApplying: AnyObject {
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy)
    func activate(ignoringOtherApps: Bool)
}

/// Live applicator that forwards to the shared application instance.
@MainActor
final class NSApplicationActivationPolicyApplicator: ActivationPolicyApplying {
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        NSApp.setActivationPolicy(policy)
    }

    func activate(ignoringOtherApps: Bool) {
        NSApp.activate(ignoringOtherApps: ignoringOtherApps)
    }
}

/// Tracks open Settings windows and switches between `.regular` (Dock visible) and `.accessory`.
@MainActor
final class ActivationPolicyController: ObservableObject {
    private var settingsWindowCount = 0
    private let applicator: ActivationPolicyApplying

    /// Exposed for unit tests.
    var openSettingsWindowCount: Int { settingsWindowCount }

    init(applicator: ActivationPolicyApplying? = nil) {
        self.applicator = applicator ?? NSApplicationActivationPolicyApplicator()
    }

    func settingsDidOpen() {
        settingsWindowCount += 1
        applicator.setActivationPolicy(.regular)
        applicator.activate(ignoringOtherApps: true)
    }

    func settingsDidClose() {
        settingsWindowCount = max(0, settingsWindowCount - 1)
        if settingsWindowCount == 0 {
            applicator.setActivationPolicy(.accessory)
        }
    }
}
