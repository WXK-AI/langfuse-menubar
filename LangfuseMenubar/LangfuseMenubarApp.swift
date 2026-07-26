import SwiftUI
import AppKit

@main
struct LangfuseMenubarApp: App {
    @StateObject private var model = AppModel(startsAutomatically: true)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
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
                    .accessibilityLabel("Langfuse, \(nativeMenuBarTitle)")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsRootView()
                .environmentObject(model)
                .environmentObject(appDelegate.activationPolicyController)
        }
    }

    private var nativeMenuBarTitle: String {
        return model.menuBarTitle + (model.hasAnyThresholdWarning ? " !" : "")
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
