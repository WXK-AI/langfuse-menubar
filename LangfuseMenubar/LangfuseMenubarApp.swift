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
            if model.menuBarMetric == .icon {
                Image(systemName: "waveform.path.ecg")
                    .accessibilityLabel("Langfuse")
                    .onAppear {
                        model.onAppear()
                    }
            } else {
                Text(nativeMenuBarTitle)
                    .monospacedDigit()
                    .accessibilityLabel("Langfuse, \(nativeMenuBarTitle)")
                    .onAppear {
                        model.onAppear()
                    }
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
        var title = model.menuBarMetric == .icon ? "" : model.menuBarTitle
        if model.hasAnyThresholdWarning {
            title += title.isEmpty ? "!" : " !"
        }
        return title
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
