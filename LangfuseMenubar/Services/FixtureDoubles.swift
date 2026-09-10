import Foundation

/// In-memory Keychain for fixture/demo mode — nothing touches the real Keychain.
final class FixtureKeychainStore: KeychainStoreing, @unchecked Sendable {
    private var storage: [String: Data] = [:]
    func setSecret(_ data: Data, account: String) throws { storage[account] = data }
    func getSecret(account: String) throws -> Data? { storage[account] }
    func deleteSecret(account: String) throws { storage.removeValue(forKey: account) }
}

/// Offline fixture API for demo mode — returns canned sectioned data.
struct FixtureAPIClient: LangfuseAPIClienting {
    func testConnection(host: String, publicKey: String, secretKey: String) async throws {}

    func fetchDailyMetrics(
        host: String,
        publicKey: String,
        secretKey: String,
        now: Date,
        options: MetricsFetchOptions
    ) async throws -> DailyMetrics {
        DailyMetrics.empty
    }

    func fetchMetricsSections(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        sections: Set<MetricsQuerySection>,
        now: Date,
        capabilities: CapabilityCache?
    ) async throws -> SectionedFetchResult {
        SectionedFetchResult()
    }

    func fetchLatestActivity(host: String, publicKey: String, secretKey: String) async throws -> Date? {
        nil
    }

    func fetchActivityCore(
        host: String,
        publicKey: String,
        secretKey: String,
        capabilities: CapabilityCache?,
        context: QueryContext?
    ) async throws -> ActivityFetchResult {
        .fetched(nil)
    }
}

/// Launch-at-login stub for fixture mode (reports disabled, never registers).
struct FixtureLaunchAtLogin: LaunchAtLoginControlling {
    var status: LaunchAtLoginStatus { .disabled }
    func setEnabled(_ enabled: Bool) throws {}
}
