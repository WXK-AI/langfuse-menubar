import XCTest
@testable import LangfuseMenubar

final class SettingsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "langfuse.menubar.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testDefaultThresholdsNilAndCurrencySymbol() {
        let store = SettingsStore(defaults: defaults)
        XCTAssertNil(store.dailyCostWarning)
        XCTAssertNil(store.p95LatencyWarningMs)
        XCTAssertNil(store.errorRateWarning)
        XCTAssertEqual(store.currencyDisplayStyle, .symbol)
    }

    func testThresholdRoundTripAndClear() {
        let store = SettingsStore(defaults: defaults)
        store.dailyCostWarning = 12.5
        store.p95LatencyWarningMs = 900
        store.errorRateWarning = 0.05

        XCTAssertEqual(store.dailyCostWarning!, 12.5, accuracy: 0.0001)
        XCTAssertEqual(store.p95LatencyWarningMs!, 900, accuracy: 0.0001)
        XCTAssertEqual(store.errorRateWarning!, 0.05, accuracy: 0.0001)

        store.dailyCostWarning = nil
        store.p95LatencyWarningMs = nil
        store.errorRateWarning = nil
        XCTAssertNil(store.dailyCostWarning)
        XCTAssertNil(store.p95LatencyWarningMs)
        XCTAssertNil(store.errorRateWarning)
    }

    func testCurrencyDisplayStylePersistence() {
        let store = SettingsStore(defaults: defaults)
        store.currencyDisplayStyle = .code
        XCTAssertEqual(store.currencyDisplayStyle, .code)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.currencyDisplayStyle, .code)
    }

    func testLaunchAtLoginDesiredDefaultAndPersistence() {
        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.launchAtLoginDesired)

        store.launchAtLoginDesired = true
        XCTAssertTrue(store.launchAtLoginDesired)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.launchAtLoginDesired)

        store.launchAtLoginDesired = false
        XCTAssertFalse(store.launchAtLoginDesired)
    }

    func testZeroThresholdIsDistinctFromNil() {
        let store = SettingsStore(defaults: defaults)
        store.dailyCostWarning = 0
        XCTAssertNotNil(store.dailyCostWarning)
        XCTAssertEqual(store.dailyCostWarning!, 0, accuracy: 0.0001)
    }

    func testThresholdNotificationsEnabledDefaultOnAndPersistence() {
        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.thresholdNotificationsEnabled)

        store.thresholdNotificationsEnabled = false
        XCTAssertFalse(store.thresholdNotificationsEnabled)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.thresholdNotificationsEnabled)

        store.thresholdNotificationsEnabled = true
        XCTAssertTrue(store.thresholdNotificationsEnabled)
    }
}
