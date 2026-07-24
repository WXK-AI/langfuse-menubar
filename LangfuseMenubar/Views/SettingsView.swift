import SwiftUI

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

    var body: some View {
        Form {
            generalSection
            connectionSection
            displaySection
            warningsSection
            actionsSection
            if let message = model.testConnectionMessage {
                Section {
                    Text(message)
                        .foregroundStyle(testMessageColor(message))
                        .font(.callout)
                }
            }
            if let saveMessage {
                Section {
                    Text(saveMessage)
                        .foregroundStyle(saveIsError ? Color.red : Color.green)
                        .font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func testMessageColor(_ message: String) -> Color {
        if message.hasPrefix("Connection successful") || message == "Saved." {
            return .green
        }
        if message == "Testing…" {
            return .secondary
        }
        return .red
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
        Section("Connection") {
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
            Text("Faster polling on Langfuse Cloud Hobby (100 metrics requests/day) may exhaust quota — prefer 30 min or self-hosting for 1–15 min intervals.")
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

            TextField("Daily cost (USD)", text: $model.draftDailyCostWarning)
                .textFieldStyle(.roundedBorder)
                .help("Warn when today’s cost reaches this USD amount. Leave empty to disable.")
            TextField("P95 latency (ms)", text: $model.draftP95LatencyWarningMs)
                .textFieldStyle(.roundedBorder)
                .help("Warn when P95 latency reaches this many milliseconds. Leave empty to disable.")
            TextField("Error rate (%)", text: $model.draftErrorRateWarningPercent)
                .textFieldStyle(.roundedBorder)
                .help("Warn when error rate reaches this percent (0–100). Leave empty to disable. Stored as a fraction internally.")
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
        } footer: {
            Text("Secret key is stored in the macOS Keychain. It is never written to UserDefaults or logs.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
