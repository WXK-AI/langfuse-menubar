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

/// Tracks open Settings and Insights windows and switches between `.regular`
/// (Dock visible) and `.accessory`. The Dock icon stays visible while *either*
/// window family is open: closing Settings must not hide it while Insights
/// remains open, and vice versa.
@MainActor
final class ActivationPolicyController: ObservableObject {
    private var settingsWindowCount = 0
    private var insightsWindowCount = 0
    private let applicator: ActivationPolicyApplying

    /// Exposed for unit tests.
    var openSettingsWindowCount: Int { settingsWindowCount }
    var openInsightsWindowCount: Int { insightsWindowCount }
    private var totalOpenWindows: Int { settingsWindowCount + insightsWindowCount }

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
        resignRegularIfNoWindowsRemain()
    }

    func insightsDidOpen() {
        insightsWindowCount += 1
        applicator.setActivationPolicy(.regular)
        applicator.activate(ignoringOtherApps: true)
    }

    func insightsDidClose() {
        insightsWindowCount = max(0, insightsWindowCount - 1)
        resignRegularIfNoWindowsRemain()
    }

    private func resignRegularIfNoWindowsRemain() {
        if totalOpenWindows == 0 {
            applicator.setActivationPolicy(.accessory)
        }
    }
}
