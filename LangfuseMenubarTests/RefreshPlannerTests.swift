import XCTest
@testable import LangfuseMenubar

final class RefreshPlannerTests: XCTestCase {
    func testShouldFetchBreakdownWhenNeverFetched() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(
            RefreshPlanner.shouldFetchBreakdown(now: now, lastBreakdown: nil, force: false)
        )
    }

    func testShouldFetchBreakdownWhenForced() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let recent = now.addingTimeInterval(-60)
        XCTAssertTrue(
            RefreshPlanner.shouldFetchBreakdown(now: now, lastBreakdown: recent, force: true)
        )
    }

    func testShouldNotFetchBreakdownWithinHourOnTimer() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let thirtyMinAgo = now.addingTimeInterval(-30 * 60)
        XCTAssertFalse(
            RefreshPlanner.shouldFetchBreakdown(now: now, lastBreakdown: thirtyMinAgo, force: false)
        )
    }

    func testShouldFetchBreakdownAfterHour() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let hourAgo = now.addingTimeInterval(-3600)
        XCTAssertTrue(
            RefreshPlanner.shouldFetchBreakdown(now: now, lastBreakdown: hourAgo, force: false)
        )
        let justUnder = now.addingTimeInterval(-3599)
        XCTAssertFalse(
            RefreshPlanner.shouldFetchBreakdown(now: now, lastBreakdown: justUnder, force: false)
        )
    }

    func testAutomaticRefreshPausedWhileRateLimited() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let until = now.addingTimeInterval(900)
        XCTAssertFalse(
            RefreshPlanner.shouldRunAutomaticRefresh(now: now, rateLimitedUntil: until)
        )
        XCTAssertTrue(
            RefreshPlanner.shouldRunAutomaticRefresh(now: until, rateLimitedUntil: until)
        )
        XCTAssertTrue(
            RefreshPlanner.shouldRunAutomaticRefresh(now: now, rateLimitedUntil: nil)
        )
    }

    func testDefaultRefreshIntervalIsThirty() {
        XCTAssertEqual(RefreshInterval.default, .thirty)
        XCTAssertEqual(RefreshInterval.default.rawValue, 30)
    }

    func testSettingsStoreDefaultRefreshIntervalWhenUnset() {
        let suite = "test.langfuse.menubar.refresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.refreshInterval, .thirty)
        defaults.removePersistentDomain(forName: suite)
    }

    func testSettingsStorePersistsCustomInterval() {
        let suite = "test.langfuse.menubar.refresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = SettingsStore(defaults: defaults)
        store.refreshInterval = .five
        XCTAssertEqual(store.refreshInterval, .five)
        defaults.removePersistentDomain(forName: suite)
    }
}
