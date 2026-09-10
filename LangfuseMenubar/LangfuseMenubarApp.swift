import SwiftUI
import AppKit

@main
struct LangfuseMenubarApp: App {
    @StateObject private var model: AppModel
    @StateObject private var insightsViewModel: InsightsViewModel
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // `-fixture <name>` launches a demo model with no Keychain, network,
        // notification, or launch-at-login side effects (UI snapshots, QA).
        // `-insights-demo <complete|partial|disconnected>` pins the Insights
        // window to a contract fixture with a deterministic clock.
        let args = ProcessInfo.processInfo.arguments
        let initial: AppModel
        if let index = args.firstIndex(of: "-fixture"), index + 1 < args.count {
            initial = AppModel.fixture(args[index + 1])
        } else {
            initial = AppModel(startsAutomatically: true)
        }
        _model = StateObject(wrappedValue: initial)
        _insightsViewModel = StateObject(wrappedValue: Self.makeInsightsViewModel(arguments: args))
        appDelegate.onDidBecomeActive = { [initial] in
            initial.reconcileNotificationPermission()
        }
    }

    /// Until GLM 5.3's production provider ships, the window loads a labeled
    /// Builds the Insights view model. Demo providers run ONLY when an
    /// explicit `-insights-demo <name>` argument is present; a normal
    /// production launch never defaults to demo data. Until GLM's production
    /// provider is wired in, a normal launch renders a disconnected state.
    private static func makeInsightsViewModel(arguments: [String]) -> InsightsViewModel {
        if let index = arguments.firstIndex(of: "-insights-demo"),
           index + 1 < arguments.count,
           let named = InsightsDemoDataset(rawValue: arguments[index + 1]) {
            return InsightsViewModel(provider: DemoInsightsProvider(dataset: named))
        }
        // TODO(integration): replace with GLM's production InsightsProviding.
        return InsightsViewModel(provider: DisconnectedInsightsProvider())
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
                .environmentObject(insightsViewModel)
        } label: {
            if model.menuBarMetric == .icon {
                Image("MenuBarIcon")
                    .renderingMode(.template)
                    .accessibilityLabel("Langfuse")
            } else {
                // MenuBarExtra keeps the width it measured for the previous title, which
                // truncates a longer one; `fixedSize` plus a title-keyed identity forces
                // the status item to measure the new text.
                Text(nativeMenuBarTitle)
                    .monospacedDigit()
                    .fixedSize()
                    .id(nativeMenuBarTitle)
                    .accessibilityLabel("Langfuse, \(menuBarAccessibilityStatus)")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsRootView()
                .environmentObject(model)
                .environmentObject(appDelegate.activationPolicyController)
        }

        Window("Usage Insights", id: InsightsWindow.sceneID) {
            InsightsRootView(viewModel: insightsViewModel)
                .environmentObject(model)
                .frame(
                    minWidth: InsightsWindow.minWidth, idealWidth: InsightsWindow.defaultWidth,
                    minHeight: InsightsWindow.minHeight, idealHeight: InsightsWindow.defaultHeight
                )
                .onAppear { appDelegate.activationPolicyController.insightsDidOpen() }
                .onDisappear { appDelegate.activationPolicyController.insightsDidClose() }
        }
        .defaultSize(width: InsightsWindow.defaultWidth, height: InsightsWindow.defaultHeight)
        .keyboardShortcut("i", modifiers: [.command, .option])
        .windowToolbarStyle(.unified)
    }

    private var nativeMenuBarTitle: String {
        var title = model.menuBarTitle
        if model.hasAnyThresholdWarning {
            title += " !"
        }
        // Compact stale cue: a value that no longer refreshes must not look healthy.
        if model.isStale || model.isRateLimited {
            title += " ◌"
        }
        return title
    }

    private var menuBarAccessibilityStatus: String {
        var status = nativeMenuBarTitle
        if model.isStale {
            status += ", showing stale data"
        }
        if model.isRateLimited {
            status += ", rate limited"
        }
        return status
    }
}

/// Window geometry + scene identity for the Insights window.
enum InsightsWindow {
    static let sceneID = "insights"
    static let defaultWidth: CGFloat = 1120
    static let defaultHeight: CGFloat = 780
    static let minWidth: CGFloat = 900
    static let minHeight: CGFloat = 640
}

/// Keeps the app as a menu-bar agent (no Dock icon) when no windows are open.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let activationPolicyController = ActivationPolicyController()
    /// Reconciles notification permission when the app activates.
    var onDidBecomeActive: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        onDidBecomeActive?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
