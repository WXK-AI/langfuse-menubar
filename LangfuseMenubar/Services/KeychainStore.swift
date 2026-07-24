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

    /// Atomic-ish update: prefer `SecItemUpdate` over delete-then-add so a failure
    /// cannot leave the account without a working secret.
    func setSecret(_ data: Data, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Probe existence without returning the secret value.
        let existsStatus = SecItemCopyMatching(baseQuery as CFDictionary, nil)

        if existsStatus == errSecSuccess {
            let attributes: [String: Any] = [
                kSecValueData as String: data
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecSuccess {
                return
            }
            // Race: item disappeared between probe and update — fall through to add once.
            if updateStatus != errSecItemNotFound {
                throw AppError.keychain("Unable to update credential (OSStatus \(updateStatus)).")
            }
        } else if existsStatus != errSecItemNotFound {
            throw AppError.keychain("Unable to inspect credential (OSStatus \(existsStatus)).")
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw AppError.keychain("Unable to store credential (OSStatus \(addStatus)).")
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
