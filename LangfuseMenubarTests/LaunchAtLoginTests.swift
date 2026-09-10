import XCTest
@testable import LangfuseMenubar

final class LaunchAtLoginStatusMapperTests: XCTestCase {
    func testMapsEnabled() {
        XCTAssertEqual(
            LaunchAtLoginStatusMapper.map(LaunchAtLoginServiceStatus.enabled),
            .enabled
        )
    }

    func testMapsRequiresApproval() {
        XCTAssertEqual(
            LaunchAtLoginStatusMapper.map(LaunchAtLoginServiceStatus.requiresApproval),
            .requiresApproval
        )
    }

    func testMapsNotRegisteredAndNotFoundToDisabled() {
        XCTAssertEqual(
            LaunchAtLoginStatusMapper.map(LaunchAtLoginServiceStatus.notRegistered),
            .disabled
        )
        XCTAssertEqual(
            LaunchAtLoginStatusMapper.map(LaunchAtLoginServiceStatus.notFound),
            .disabled
        )
    }

    func testMapsUnknownToUnavailable() {
        XCTAssertEqual(
            LaunchAtLoginStatusMapper.map(LaunchAtLoginServiceStatus.unknown),
            .unavailable
        )
    }
}

/// Mock `LaunchAtLoginControlling` for AppModel / controller behavior without SMAppService.
final class MockLaunchAtLoginController: LaunchAtLoginControlling, @unchecked Sendable {
    var status: LaunchAtLoginStatus
    var setEnabledCalls: [Bool] = []
    var errorToThrow: Error?

    init(status: LaunchAtLoginStatus = .disabled) {
        self.status = status
    }

    func setEnabled(_ enabled: Bool) throws {
        if let errorToThrow {
            throw errorToThrow
        }
        setEnabledCalls.append(enabled)
        status = enabled ? .enabled : .disabled
    }
}

@MainActor
final class LaunchAtLoginControllerBehaviorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.launchlogin.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testSetEnabledSuccessPersistsDesiredAndUpdatesStatus() {
        let mock = MockLaunchAtLoginController(status: .disabled)
        let store = SettingsStore(defaults: defaults)
        let model = AppModel(
            settings: store,
            keychain: MockKeychainStore(),
            api: MockNoopAPIClient(),
            launchAtLogin: mock
        )

        model.setLaunchAtLoginEnabled(true)

        XCTAssertEqual(mock.setEnabledCalls, [true])
        XCTAssertTrue(store.launchAtLoginDesired)
        XCTAssertEqual(model.launchAtLoginStatus, .enabled)
        XCTAssertTrue(model.launchAtLoginEnabled)
        XCTAssertNil(model.launchAtLoginMessage)
        XCTAssertNil(model.launchAtLoginStatusCaption)
    }

    func testSetEnabledFailureShowsMessageAndRevertsToggle() {
        let mock = MockLaunchAtLoginController(status: .disabled)
        mock.errorToThrow = AppError.launchAtLogin("denied")
        let store = SettingsStore(defaults: defaults)
        let model = AppModel(
            settings: store,
            keychain: MockKeychainStore(),
            api: MockNoopAPIClient(),
            launchAtLogin: mock
        )

        model.launchAtLoginEnabled = false
        model.setLaunchAtLoginEnabled(true)

        XCTAssertTrue(mock.setEnabledCalls.isEmpty)
        XCTAssertFalse(store.launchAtLoginDesired)
        XCTAssertFalse(model.launchAtLoginEnabled)
        XCTAssertEqual(model.launchAtLoginMessage, "Could not update Launch at Login: denied")
    }

    func testRequiresApprovalKeepsToggleOnAndShowsCaption() {
        let mock = MockLaunchAtLoginController(status: .requiresApproval)
        let store = SettingsStore(defaults: defaults)
        store.launchAtLoginDesired = true
        let model = AppModel(
            settings: store,
            keychain: MockKeychainStore(),
            api: MockNoopAPIClient(),
            launchAtLogin: mock
        )

        XCTAssertTrue(model.launchAtLoginEnabled)
        XCTAssertEqual(model.launchAtLoginStatus, .requiresApproval)
        XCTAssertEqual(
            model.launchAtLoginStatusCaption,
            "Enable in System Settings → General → Login Items"
        )
    }

    func testReconcileOnLaunchReRegistersWhenDesiredButDisabled() {
        let mock = MockLaunchAtLoginController(status: .disabled)
        let store = SettingsStore(defaults: defaults)
        store.launchAtLoginDesired = true
        let model = AppModel(
            settings: store,
            keychain: MockKeychainStore(),
            api: MockNoopAPIClient(),
            launchAtLogin: mock
        )

        XCTAssertEqual(mock.setEnabledCalls, [true])
        XCTAssertEqual(model.launchAtLoginStatus, .enabled)
        XCTAssertTrue(model.launchAtLoginEnabled)
    }

    func testReconcileOnLaunchUnregistersWhenNotDesiredButEnabled() {
        let mock = MockLaunchAtLoginController(status: .enabled)
        let store = SettingsStore(defaults: defaults)
        store.launchAtLoginDesired = false
        let model = AppModel(
            settings: store,
            keychain: MockKeychainStore(),
            api: MockNoopAPIClient(),
            launchAtLogin: mock
        )

        XCTAssertEqual(mock.setEnabledCalls, [false])
        XCTAssertEqual(model.launchAtLoginStatus, .disabled)
        XCTAssertFalse(model.launchAtLoginEnabled)
    }
}

// MARK: - Minimal test doubles (shared with other AppModel tests if needed)

private final class MockKeychainStore: KeychainStoreing, @unchecked Sendable {
    func setSecret(_ data: Data, account: String) throws {}
    func getSecret(account: String) throws -> Data? { nil }
    func deleteSecret(account: String) throws {}
}

private struct MockNoopAPIClient: LangfuseAPIClienting {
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

    func fetchLatestActivity(
        host: String,
        publicKey: String,
        secretKey: String
    ) async throws -> Date? {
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
