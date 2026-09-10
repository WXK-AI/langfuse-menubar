import AppKit
import XCTest
@testable import LangfuseMenubar

@MainActor
final class MockActivationPolicyApplicator: ActivationPolicyApplying {
    private(set) var policies: [NSApplication.ActivationPolicy] = []
    private(set) var activateCallCount = 0
    private(set) var lastActivateIgnoringOtherApps: Bool?

    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        policies.append(policy)
    }

    func activate(ignoringOtherApps: Bool) {
        activateCallCount += 1
        lastActivateIgnoringOtherApps = ignoringOtherApps
    }
}

@MainActor
final class ActivationPolicyControllerTests: XCTestCase {
    func testOpenSetsRegularAndActivates() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidOpen()

        XCTAssertEqual(controller.openSettingsWindowCount, 1)
        XCTAssertEqual(mock.policies, [.regular])
        XCTAssertEqual(mock.activateCallCount, 1)
        XCTAssertEqual(mock.lastActivateIgnoringOtherApps, true)
    }

    func testCloseLastWindowSetsAccessory() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidOpen()
        controller.settingsDidClose()

        XCTAssertEqual(controller.openSettingsWindowCount, 0)
        XCTAssertEqual(mock.policies, [.regular, .accessory])
    }

    func testNestedOpenKeepsRegularUntilLastClose() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidOpen()
        controller.settingsDidOpen()
        XCTAssertEqual(controller.openSettingsWindowCount, 2)
        XCTAssertEqual(mock.policies, [.regular, .regular])

        controller.settingsDidClose()
        XCTAssertEqual(controller.openSettingsWindowCount, 1)
        // Still open — must not drop to accessory yet.
        XCTAssertEqual(mock.policies, [.regular, .regular])

        controller.settingsDidClose()
        XCTAssertEqual(controller.openSettingsWindowCount, 0)
        XCTAssertEqual(mock.policies, [.regular, .regular, .accessory])
    }

    func testCloseBelowZeroDoesNotGoNegative() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidClose()
        controller.settingsDidClose()

        XCTAssertEqual(controller.openSettingsWindowCount, 0)
        // Closing with zero open still sets accessory (count stays 0).
        XCTAssertEqual(mock.policies, [.accessory, .accessory])
    }

    // MARK: - Settings + Insights interplay

    func testClosingSettingsKeepsDockWhileInsightsOpen() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.insightsDidOpen()
        controller.settingsDidOpen()
        controller.settingsDidClose()

        XCTAssertEqual(controller.openSettingsWindowCount, 0)
        XCTAssertEqual(controller.openInsightsWindowCount, 1)
        XCTAssertEqual(mock.policies, [.regular, .regular],
                       "Dock must stay visible while Insights remains open")
    }

    func testClosingInsightsKeepsDockWhileSettingsOpen() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidOpen()
        controller.insightsDidOpen()
        controller.insightsDidClose()

        XCTAssertEqual(controller.openInsightsWindowCount, 0)
        XCTAssertEqual(mock.policies, [.regular, .regular],
                       "Dock must stay visible while Settings remains open")
    }

    func testAccessoryOnlyAfterBothFamiliesClose() {
        let mock = MockActivationPolicyApplicator()
        let controller = ActivationPolicyController(applicator: mock)

        controller.settingsDidOpen()
        controller.insightsDidOpen()
        controller.settingsDidClose()
        controller.insightsDidClose()

        XCTAssertEqual(mock.policies, [.regular, .regular, .accessory])
    }
}
