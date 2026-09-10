import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Langfuse Menubar")
                    .font(.title2.weight(.semibold))
                Text("Connect your Langfuse project to see today’s cost in the menu bar. Credentials stay on this Mac — the secret key is stored in Keychain only.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                ConnectionFormFields()
            }
            .formStyle(.grouped)

            ConnectionTestStateView(state: model.connectionTestState)

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Test Connection") {
                    errorMessage = nil
                    model.testConnection()
                }
                .disabled(model.isTestingConnection)

                Spacer()

                Button("Save & Continue") {
                    do {
                        try model.saveSettings()
                        errorMessage = nil
                    } catch {
                        errorMessage = AppError.map(error).errorDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Pick your host, then create API keys in Langfuse → Project Settings → API Keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    hostPresetButton(title: "EU Cloud", host: "https://cloud.langfuse.com")
                    hostPresetButton(title: "US Cloud", host: "https://us.cloud.langfuse.com")
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hostPresetButton(title: String, host: String) -> some View {
        Button(title) {
            model.draftHost = host
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
