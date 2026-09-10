import XCTest
@testable import LangfuseMenubar

/// Presentation tests for the Insights window: formatting, quota semantics,
/// heatmap semantics (unknown vs zero), filtering, and demo labeling.
/// View-level logic is exercised through `InsightsViewModel` with an
/// in-memory provider — no network, no storage.
@MainActor
final class InsightsPresentationTests: XCTestCase {

    private let kualaLumpur = TimeZone(identifier: "Asia/Kuala_Lumpur")!
    private let fixtureNow = InsightsFormatting.parseISO8601("2026-09-09T15:00:00Z")!

    // MARK: - Helpers

    private func makeSnapshot(
        mode: InsightsPreviewMode = .demo,
        days: [InsightsPreviewDay],
        cards: [InsightsPreviewCard] = [],
        sources: [InsightsPreviewSource] = [],
        quotaAccounts: [InsightsPreviewQuotaAccount] = []
    ) -> InsightsPreviewSnapshot {
        InsightsPreviewSnapshot(
            schemaVersion: 1,
            mode: mode,
            generatedAt: fixtureNow,
            query: InsightsPreviewQuery(
                startDay: days.first?.day ?? "2026-09-01",
                endDay: days.last?.day ?? "2026-09-09",
                timeZone: "Asia/Kuala_Lumpur",
                sourceIds: sources.map(\.id),
                metric: "tokens"
            ),
            sources: sources,
            cards: cards,
            heatmap: InsightsPreviewHeatmap(metric: "tokens", unit: .tokens, timeZone: "Asia/Kuala_Lumpur", days: days),
            trend: InsightsPreviewTrend(metric: "tokens", unit: .tokens, days: days),
            breakdowns: [],
            quotaAccounts: quotaAccounts,
            insights: []
        )
    }

    private func makeSource(
        id: String,
        state: InsightsPreviewSourceState = .connected,
        capabilities: [InsightsPreviewCapability] = [.tokenHistory]
    ) -> InsightsPreviewSource {
        InsightsPreviewSource(
            id: id,
            displayName: id,
            harnessId: "test.harness",
            providerId: "test",
            accountId: "acct",
            state: state,
            capabilities: capabilities,
            collectionStartDay: "2026-03-12",
            lastSuccessAt: fixtureNow,
            overlapPolicy: .primary,
            coverageNote: nil
        )
    }

    private func makeViewModel(
        snapshot: InsightsPreviewSnapshot,
        now: Date? = nil
    ) -> InsightsViewModel {
        let provider = StubInsightsProvider(snapshot: snapshot)
        return InsightsViewModel(
            provider: provider,
            clock: FixedInsightsClock(fixed: now ?? fixtureNow),
            timeZone: kualaLumpur
        )
    }

    private func day(_ day: String, value: Double?, coverage: InsightsPreviewCoverage, sources: [String] = ["s1"]) -> InsightsPreviewDay {
        InsightsPreviewDay(day: day, value: value, coverage: coverage, sourceIds: value == nil ? [] : sources)
    }

    // MARK: - Unknown vs zero

    func testUnknownDayKeepsNilValueAndZeroDayKeepsZero() async {
        let days = [
            day("2026-09-07", value: nil, coverage: .unavailable),
            day("2026-09-08", value: 0, coverage: .complete),
            day("2026-09-09", value: 42, coverage: .complete)
        ]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        XCTAssertNil(viewModel.heatmapDay(id: "2026-09-07")?.value, "Unknown history must stay nil, never coerced to zero")
        XCTAssertEqual(viewModel.heatmapDay(id: "2026-09-08")?.value, 0, "A measured zero is a real value")
        XCTAssertEqual(viewModel.heatmapDay(id: "2026-09-09")?.value, 42)
    }

    func testUnknownDaysDoNotCountAsInactiveInCoverageNotice() async {
        let days = (1...9).map { day(String(format: "2026-09-%02d", $0), value: nil, coverage: .unavailable) }
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        XCTAssertNotNil(viewModel.coverageNotice)
        XCTAssertTrue(viewModel.coverageNotice?.contains("9 days") == true)
        XCTAssertTrue(viewModel.coverageNotice?.contains("unknown is not zero") == true)
    }

    // MARK: - Day selection

    func testDaySelectionAndClear() async {
        let days = (1...9).map { day(String(format: "2026-09-%02d", $0), value: Double($0), coverage: .complete) }
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        viewModel.selectDay("2026-09-05")
        XCTAssertEqual(viewModel.selectedDay, "2026-09-05")
        XCTAssertEqual(viewModel.selectedDaySummary?.day.value, 5)

        viewModel.clearDaySelection()
        XCTAssertNil(viewModel.selectedDay)
        XCTAssertNil(viewModel.selectedDaySummary)
    }

    func testFutureDaySelectionIsRejected() async {
        let days = (1...11).map { day(String(format: "2026-09-%02d", $0), value: 1, coverage: .complete) }
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        XCTAssertTrue(viewModel.isFutureDay("2026-09-10"), "Days after the clock's reporting day are future")
        XCTAssertFalse(viewModel.isFutureDay("2026-09-09"))
        viewModel.selectDay("2026-09-10")
        XCTAssertNil(viewModel.selectedDay, "Future days are disabled, not selectable")
    }

    func testPartialDaySelectionSetsCoverageNotice() async {
        let days = [day("2026-09-09", value: 10, coverage: .partial)]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        viewModel.selectDay("2026-09-09")
        XCTAssertEqual(viewModel.selectionCoverageNotice, "This day includes only part of the selected sources; missing sources are not counted as inactive.")
    }

    func testKeyboardMoveSelectionStepsOverFutureDays() async {
        let days = (7...10).map { day(String(format: "2026-09-%02d", $0), value: 1, coverage: .complete) }
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        // 2026-09-10 is future relative to the pinned clock (2026-09-09).
        XCTAssertEqual(viewModel.moveDaySelection(from: "2026-09-09", byDays: 1), nil)
        XCTAssertEqual(viewModel.moveDaySelection(from: "2026-09-08", byDays: 1), "2026-09-09")
        XCTAssertEqual(viewModel.moveDaySelection(from: "2026-09-09", byDays: -7), nil)
    }

    // MARK: - Source / metric filtering

    func testDeselectingAllSourcesLeavesNoSelectableMetricDataButNoCrash() async {
        let days = [day("2026-09-09", value: 5, coverage: .complete)]
        let source = makeSource(id: "s1")
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [source]))
        await viewModel.loadInitial()

        viewModel.toggleSource(source)
        XCTAssertEqual(viewModel.selectedSourceIDs, [])
        XCTAssertTrue(viewModel.availableMetrics.isEmpty)
    }

    func testAvailableMetricsFollowSourceCapabilities() async {
        let source = makeSource(id: "s1", capabilities: [.tokenHistory, .quotaWindows])
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: [], sources: [source]))
        await viewModel.loadInitial()

        XCTAssertEqual(viewModel.availableMetrics, [.tokens], "Requests/turns/sessions stay hidden when no source reports them")
    }

    // MARK: - Stable source catalog

    func testSourceCatalogSurvivesDeselectReselectAndSelectAll() async {
        let sourceA = makeSource(id: "a")
        let sourceB = makeSource(id: "b")
        let days = [day("2026-09-09", value: 5, coverage: .complete)]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [sourceA, sourceB]))
        await viewModel.loadInitial()

        XCTAssertEqual(Set(viewModel.selectableSources.map(\.id)), ["a", "b"], "Catalog starts with both sources")

        // Deselect B: it must stay in the catalog even though the re-query
        // returns a filtered snapshot.
        viewModel.toggleSource(sourceB)
        await Task.yield()
        XCTAssertEqual(Set(viewModel.selectableSources.map(\.id)), ["a", "b"], "Deselecting B must not remove it from the filter list")
        XCTAssertEqual(viewModel.selectedSourceIDs, ["a"])

        // Re-enable B.
        viewModel.toggleSource(sourceB)
        await Task.yield()
        XCTAssertEqual(viewModel.selectedSourceIDs, ["a", "b"])

        // Deselect B again, then select All — both must come back.
        viewModel.toggleSource(sourceB)
        await Task.yield()
        viewModel.selectAllSources()
        await Task.yield()
        XCTAssertTrue(viewModel.allSourcesSelected)
        XCTAssertEqual(Set(viewModel.selectableSources.map(\.id)), ["a", "b"], "Select All restores A+B")
    }

    // MARK: - Coverage-aware streak

    func testStreakMeasuredWhenHistoryComplete() async {
        let days = [
            day("2026-09-06", value: 1, coverage: .complete),
            day("2026-09-07", value: 1, coverage: .complete),
            day("2026-09-08", value: 0, coverage: .complete),
            day("2026-09-09", value: 1, coverage: .complete)
        ]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        XCTAssertEqual(viewModel.currentStreak, .measured(text: "1"), "Measured zero ends the streak; only the trailing active day counts")
    }

    func testStreakUnavailableWhenRecentDaysUnknown() async {
        let days = [
            day("2026-09-07", value: 5, coverage: .complete),
            day("2026-09-08", value: nil, coverage: .unavailable),
            day("2026-09-09", value: nil, coverage: .unavailable)
        ]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        guard case .unavailable = viewModel.currentStreak else {
            return XCTFail("Unknown recent days must make the streak unavailable, got \(viewModel.currentStreak)")
        }
    }

    func testStreakPartialWhenActiveDaysThenUnknown() async {
        let days = [
            day("2026-09-05", value: nil, coverage: .unavailable),
            day("2026-09-06", value: 1, coverage: .complete),
            day("2026-09-07", value: 1, coverage: .complete),
            day("2026-09-08", value: 1, coverage: .complete),
            day("2026-09-09", value: 1, coverage: .complete)
        ]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        guard case .partial(let text, _) = viewModel.currentStreak else {
            return XCTFail("Active days followed by unknown history must be a partial floor, got \(viewModel.currentStreak)")
        }
        XCTAssertEqual(text, "4+")
    }

    func testStreakZeroIsMeasuredNotBroken() async {
        let days = [
            day("2026-09-08", value: 3, coverage: .complete),
            day("2026-09-09", value: 0, coverage: .complete)
        ]
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: days, sources: [makeSource(id: "s1")]))
        await viewModel.loadInitial()

        XCTAssertEqual(viewModel.currentStreak, .measured(text: "0"), "A measured zero is a real 0-day streak, not a broken/unknown one")
    }

    // MARK: - Cache-hit gating

    func testCacheHitRateRequiresTokenSemantics() {
        let withoutSemantics = ModelCost(
            name: "m", cost: 1, inputTokens: 100, outputTokens: 10,
            cacheReadTokens: 50, cacheCreationTokens: 10, hasCacheTokenSemantics: false
        )
        XCTAssertNil(withoutSemantics.cacheHitRate, "No derived rate without backend token-category semantics")

        let withSemantics = ModelCost(
            name: "m", cost: 1, inputTokens: 100, outputTokens: 10,
            cacheReadTokens: 60, cacheCreationTokens: 40, hasCacheTokenSemantics: true
        )
        XCTAssertEqual(withSemantics.cacheHitRate ?? 0, 0.3, accuracy: 0.001, "60 / (100+60+40) = 0.3 when semantics are guaranteed")

        let noReads = ModelCost(name: "m", cost: 1, inputTokens: 100, hasCacheTokenSemantics: true)
        XCTAssertNil(noReads.cacheHitRate, "No rate without cache-read tokens")
    }

    // MARK: - Quota math

    func testRemainingPercentDerivation() {
        XCTAssertEqual(InsightsFormatting.remainingPercent(usedPercent: 31), 69)
        XCTAssertEqual(InsightsFormatting.remainingPercent(usedPercent: 100), 0)
        XCTAssertEqual(InsightsFormatting.remainingPercent(usedPercent: 132), 0, "Remaining clamps at zero for display")
        XCTAssertNil(InsightsFormatting.remainingPercent(usedPercent: nil))
    }

    func testUsedPercentAbove100PreservesTextAndClampsBar() {
        XCTAssertEqual(InsightsFormatting.clampedBarFraction(usedPercent: 132), 1.0, "Bar clamps at 100%")
        XCTAssertEqual(InsightsFormatting.clampedBarFraction(usedPercent: 45), 0.45)
        XCTAssertEqual(InsightsFormatting.percentString(132), "132%", "Reported percentage is never altered")
    }

    func testPastResetWithStaleSourceStaysUnconfirmed() async {
        let staleReset = InsightsFormatting.parseISO8601("2026-09-09T14:00:00Z")! // before fixture now
        let account = InsightsPreviewQuotaAccount(
            accountId: "a1",
            providerId: "test",
            displayName: "Test account",
            planName: "Plan",
            bucketScopeId: "a1/bucket",
            sourceId: "s1",
            state: .available,
            origin: .push,
            observedAt: InsightsFormatting.parseISO8601("2026-09-09T13:00:00Z")!,
            staleAfter: InsightsFormatting.parseISO8601("2026-09-09T13:05:00Z")!,
            windows: [
                InsightsPreviewQuotaWindow(id: "w", label: "5-hour window", durationMinutes: 300, usedPercent: 64, resetAt: staleReset)
            ]
        )
        let viewModel = makeViewModel(snapshot: makeSnapshot(days: [], sources: [makeSource(id: "s1")], quotaAccounts: [account]))
        await viewModel.loadInitial()

        XCTAssertEqual(viewModel.effectiveQuotaState(account), .stale, "Past staleAfter renders stale even when the snapshot said available")
        XCTAssertTrue(viewModel.hasUnconfirmedReset(account), "Elapsed reset must read as unconfirmed, never as a refill")

        let resetText = InsightsFormatting.resetText(resetAt: staleReset, now: fixtureNow)
        XCTAssertTrue(resetText?.contains("awaiting confirmation") == true)
    }

    func testQuotaSortingClosestToLimit() async {
        func account(_ id: String, used: Double?) -> InsightsPreviewQuotaAccount {
            InsightsPreviewQuotaAccount(
                accountId: id, providerId: "p", displayName: id, planName: nil,
                bucketScopeId: id, sourceId: "s1", state: .available, origin: .poll,
                observedAt: fixtureNow, staleAfter: nil,
                windows: [InsightsPreviewQuotaWindow(id: "w", label: "Window", durationMinutes: nil, usedPercent: used, resetAt: nil)]
            )
        }
        let snapshot = makeSnapshot(days: [], sources: [makeSource(id: "s1")], quotaAccounts: [account("low", used: 10), account("unknown", used: nil), account("high", used: 95)])
        let viewModel = makeViewModel(snapshot: snapshot)
        await viewModel.loadInitial()

        XCTAssertEqual(viewModel.quotaAccounts.map(\.accountId), ["high", "low", "unknown"], "Closest to limit first; unknown last, never treated as 0% or 100%")
    }

    // MARK: - Demo labeling

    func testDemoSnapshotIsLabeled() async {
        let viewModel = makeViewModel(snapshot: makeSnapshot(mode: .demo, days: []))
        await viewModel.loadInitial()
        XCTAssertTrue(viewModel.isDemo)
    }

    func testLiveSnapshotIsNotDemoLabeled() async {
        let viewModel = makeViewModel(snapshot: makeSnapshot(mode: .live, days: []))
        await viewModel.loadInitial()
        XCTAssertFalse(viewModel.isDemo)
    }

    // MARK: - Formatting

    func testBasisLabelsKeepMoneyDistinction() {
        XCTAssertEqual(InsightsFormatting.basisLabel(.apiEquivalentEstimate), "API-equivalent estimate")
        XCTAssertEqual(InsightsFormatting.basisLabel(.observedApiCost), "Observed API cost")
        XCTAssertEqual(InsightsFormatting.basisLabel(.providerBilled), "Provider billed")
        XCTAssertNotEqual(InsightsFormatting.basisLabel(.apiEquivalentEstimate), InsightsFormatting.basisLabel(.providerBilled))
    }

    func testAbbreviatedAndExactValues() {
        XCTAssertEqual(InsightsFormatting.abbreviated(36_780_768), "36.8M")
        XCTAssertEqual(InsightsFormatting.abbreviated(365_339), "365K")
        XCTAssertEqual(InsightsFormatting.abbreviated(842), "842")
        XCTAssertEqual(InsightsFormatting.grouped(36_780_768), "36,780,768")
    }

    func testDayParsingInReportingTimeZone() {
        let date = InsightsFormatting.date(forDay: "2026-03-12", timeZone: kualaLumpur)
        XCTAssertNotNil(date)
        XCTAssertEqual(InsightsFormatting.dayString(for: date!, timeZone: kualaLumpur), "2026-03-12")
        XCTAssertNil(InsightsFormatting.date(forDay: "not-a-day", timeZone: kualaLumpur))
    }
}

/// In-memory provider for presentation tests.
@MainActor
private final class StubInsightsProvider: InsightsProviding {
    private(set) var snapshot: InsightsPreviewSnapshot?
    private(set) var isLoading = false
    private(set) var lastError: InsightsProviderError?
    private(set) var loadCount = 0

    init(snapshot: InsightsPreviewSnapshot) {
        self.snapshot = snapshot
    }

    func load(query: InsightsPreviewQuery) async {
        loadCount += 1
    }

    func refresh() async {}
}
