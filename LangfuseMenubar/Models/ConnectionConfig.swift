import Foundation

/// Non-secret connection settings (secrets live in Keychain under `id`).
struct ConnectionConfig: Equatable, Sendable, Identifiable {
    var id: UUID
    var displayName: String
    var hostString: String
    /// Public API key identifier (not secret). May also be mirrored in Keychain.
    var publicKey: String

    init(
        id: UUID = UUID(),
        displayName: String = "Langfuse",
        hostString: String = "https://cloud.langfuse.com",
        publicKey: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.hostString = hostString
        self.publicKey = publicKey
    }

    var hasCredentialsShape: Bool {
        !publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !hostString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
