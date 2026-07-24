import Foundation
import Security

/// Keychain access for secret credentials. Never log account payloads.
protocol KeychainStoreing: Sendable {
    func setSecret(_ data: Data, account: String) throws
    func getSecret(account: String) throws -> Data?
    func deleteSecret(account: String) throws
}

enum KeychainAccount {
    static func secretKey(connectionId: UUID) -> String {
        "secretKey.\(connectionId.uuidString)"
    }

    static func publicKey(connectionId: UUID) -> String {
        "publicKey.\(connectionId.uuidString)"
    }
}

struct KeychainStore: KeychainStoreing, Sendable {
    let service: String

    init(service: String = "com.local.LangfuseMenubar") {
        self.service = service
    }

    func setSecret(_ data: Data, account: String) throws {
        try deleteSecret(account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AppError.keychain("Unable to store credential (OSStatus \(status)).")
        }
    }

    func getSecret(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AppError.keychain("Unable to read credential (OSStatus \(status)).")
        }
        return item as? Data
    }

    func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AppError.keychain("Unable to delete credential (OSStatus \(status)).")
        }
    }

    // MARK: - String helpers

    func setString(_ value: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw AppError.keychain("Invalid UTF-8 for credential.")
        }
        try setSecret(data, account: account)
    }

    func getString(account: String) throws -> String? {
        guard let data = try getSecret(account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
