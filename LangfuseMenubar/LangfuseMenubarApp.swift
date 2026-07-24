import SwiftUI
import AppKit

@main
struct LangfuseMenubarApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
        } label: {
            MenuBarLabelView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsRootView()
                .environmentObject(model)
                .environmentObject(appDelegate.activationPolicyController)
        }
    }
}

/// Keeps the app as a menu-bar agent (no Dock icon) when Settings is closed.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let activationPolicyController = ActivationPolicyController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
