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
                TextField("Display name", text: $model.draftDisplayName)
                    .textFieldStyle(.roundedBorder)
                TextField("Host URL", text: $model.draftHost)
                    .textFieldStyle(.roundedBorder)
                TextField("Public key", text: $model.draftPublicKey)
                    .textFieldStyle(.roundedBorder)
                SecureField("Secret key", text: $model.draftSecretKey)
                    .textFieldStyle(.roundedBorder)
            }
            .formStyle(.grouped)

            if let message = model.testConnectionMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(testMessageColor(message))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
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

            Text("Hosts: https://cloud.langfuse.com (EU), https://us.cloud.langfuse.com (US), or your self-hosted base URL.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func testMessageColor(_ message: String) -> Color {
        if message.hasPrefix("Connection successful") {
            return .green
        }
        if message == "Testing…" {
            return .secondary
        }
        return .orange
    }
}
