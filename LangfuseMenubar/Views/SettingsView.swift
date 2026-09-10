import SwiftUI
import AppKit

/// Settings scene root — shows onboarding until credentials are saved once.
struct SettingsRootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activationPolicy: ActivationPolicyController

    var body: some View {
        Group {
            if model.hasCompletedOnboarding {
                SettingsView()
            } else {
                OnboardingView()
            }
        }
        .frame(minWidth: 420, minHeight: 480)
        .onAppear {
            activationPolicy.settingsDidOpen()
            model.prepareSettingsForm()
        }
        .onDisappear {
            activationPolicy.settingsDidClose()
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var saveMessage: String?
    @State private var saveIsError = false
    @State private var confirmDisconnect = false

    var body: some View {
        Form {
            generalSection
            connectionSection
            displaySection
            warningsSection
            actionsSection
        }
        .formStyle(.grouped)
        .padding()
    }

    private var generalSection: some View {
        Section("General") {
            Toggle(
                "Launch at login",
                isOn: Binding(
                    get: { model.launchAtLoginEnabled },
                    set: { model.setLaunchAtLoginEnabled($0) }
                )
            )
            .disabled(model.launchAtLoginStatus == .unavailable)
            .help("Start Langfuse Menubar automatically when you log in to your Mac.")
            .accessibilityHint("Starts Langfuse Menubar automatically when you log in to your Mac.")

            if let caption = model.launchAtLoginStatusCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = model.launchAtLoginMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var connectionSection: some View {
        Section {
            ConnectionFormFields()

            if let issue = model.keychainAccessIssue {
                Label(issue, systemImage: "key.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Retry Keychain Access") {
                    model.retryKeychainAccess()
                }
            }

            ConnectionTestStateView(state: model.connectionTestState)

            if let saveMessage {
                Text(saveMessage)
                    .foregroundStyle(saveIsError ? Color.red : Color.green)
                    .font(.callout)
            }

            HStack {
                Button("Test Connection") {
                    model.testConnection()
                }
                .disabled(model.isTestingConnection)

                Spacer()

                Button("Save") {
                    do {
                        try model.saveSettings()
                        saveMessage = "Settings saved."
                        saveIsError = false
                    } catch {
                        let mapped = AppError.map(error)
                        saveMessage = mapped.errorDescription ?? "Save failed."
                        saveIsError = true
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        } header: {
            Text("Connection")
        } footer: {
            Text("The secret key is stored in the macOS Keychain. Saving applies only the values that changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var displaySection: some View {
        Section("Display") {
            Picker("Menu bar shows", selection: Binding(
                get: { model.menuBarMetric },
                set: { model.applyMenuBarMetric($0) }
            )) {
                ForEach(MenuBarMetric.allCases) { metric in
                    Text(metric.title).tag(metric)
                }
            }
            Picker("Currency", selection: Binding(
                get: { model.currencyDisplayStyle },
                set: { model.applyCurrencyDisplayStyle($0) }
            )) {
                ForEach(CurrencyDisplayStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .help("Amounts are always USD from the API; only the label style changes (no conversion).")
            Picker("Refresh interval", selection: Binding(
                get: { model.refreshInterval },
                set: { model.applyRefreshInterval($0) }
            )) {
                ForEach(RefreshInterval.allCases) { interval in
                    Text(interval.title).tag(interval)
                }
            }
            Picker("Request budget", selection: $model.requestBudget) {
                ForEach(RequestBudgetPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .help("Per-section cadences for this Mac. Langfuse Cloud Hobby allows about 100 metrics requests per day shared across the whole organization — keep headroom for other clients.")
            Text("≈\(model.estimatedDailyRequests) requests/day from this Mac (steady state, before manual refreshes). The Hobby allowance is shared across your organization.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var warningsSection: some View {
        Section {
            Toggle(
                "Send notifications for warnings",
                isOn: Binding(
                    get: { model.thresholdNotificationsEnabled },
                    set: { model.applyThresholdNotificationsEnabled($0) }
                )
            )
            .help("Post a macOS notification when a warning threshold is first crossed. Local only — no push server.")
            .accessibilityHint("Posts a local macOS notification when a warning threshold is first crossed.")

            if model.thresholdNotificationsEnabled, model.notificationPermissionGranted == false {
                Label("Notifications are off in System Settings.", systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Open Notification Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            TextField("Daily cost (USD)", text: $model.draftDailyCostWarning)
                .textFieldStyle(.roundedBorder)
                .help("Warn when today’s cost reaches this USD amount. Leave empty to disable.")
            TextField("P95 latency (ms)", text: $model.draftP95LatencyWarningMs)
                .textFieldStyle(.roundedBorder)
                .help("Warn when P95 latency reaches this many milliseconds. Leave empty to disable.")
            TextField("Error rate (%)", text: $model.draftErrorRateWarningPercent)
                .textFieldStyle(.roundedBorder)
                .help("Warn when error rate reaches this percent (0–100). Leave empty to disable.")
        } header: {
            Text("Warnings")
        } footer: {
            Text("Leave a field empty to turn that warning off. Badges use an icon and label (not color alone). Notifications fire once per breach episode (edge-triggered) and require macOS permission.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var actionsSection: some View {
        Section {
            Button(role: .destructive) {
                confirmDisconnect = true
            } label: {
                Text("Disconnect…")
            }
            .confirmationDialog(
                "Disconnect this project?",
                isPresented: $confirmDisconnect,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive) {
                    model.disconnect()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes the secret key from Keychain and clears this Mac's cached data for the connection.")
            }
        } footer: {
            Text("Disconnect removes this connection's secret and local data from this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shared connection form used by both Settings and Onboarding.
struct ConnectionFormFields: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TextField("Display name", text: $model.draftDisplayName)
            .textFieldStyle(.roundedBorder)
        TextField("Host URL", text: $model.draftHost)
            .textFieldStyle(.roundedBorder)
            .help("e.g. https://cloud.langfuse.com or your self-hosted base URL")
        TextField("Public key", text: $model.draftPublicKey)
            .textFieldStyle(.roundedBorder)
            .help("Langfuse public API key (pk-lf-…)")
        SecureField("Secret key", text: $model.draftSecretKey)
            .textFieldStyle(.roundedBorder)
            .help("Stored in Keychain only")
    }
}

/// Typed connection-test rendering — color comes from state, not message prefixes.
struct ConnectionTestStateView: View {
    let state: ConnectionTestState

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .testing:
            Label("Testing…", systemImage: "arrow.triangle.2.circlepath")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .success:
            Label("Connection successful.", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        case .failure(_, let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
