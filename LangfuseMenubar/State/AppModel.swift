import Foundation
import AppKit
import Combine

enum ConnectionStatus: Equatable, Sendable {
    case idle
    case loading
    case ok
    case error(String)
    /// No usable network path (airplane mode, link down, offline DNS).
    case offline
    /// Automatic metrics refresh paused until `until` due to HTTP 429.
    case rateLimited(until: Date)

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .loading: return "Refreshing…"
        case .ok: return "Connected"
        case .error(let message): return message
        case .offline: return "Offline"
        case .rateLimited:
            return "Rate limited — retrying later"
        }
    }

    /// SF Symbol name for popover status badge (icon-only states).
    var systemImage: String {
        switch self {
        case .idle: return "circle"
        case .loading: return "arrow.clockwise"
        case .ok: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .offline: return "wifi.slash"
        case .rateLimited: return "clock.badge.exclamationmark"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var connection: ConnectionConfig
    @Published private(set) var snapshot: UsageSnapshot = .empty
    @Published private(set) var isStale: Bool = false
    @Published private(set) var status: ConnectionStatus = .idle
    @Published private(set) var lastErrorMessage: String?
    /// Metrics-path (totals + breakdown) automatic pause after HTTP 429.
    @Published private(set) var metricsRateLimitedUntil: Date?
    /// Observations-path (latest activity) automatic pause after HTTP 429.
    @Published private(set) var observationsRateLimitedUntil: Date?
    @Published var hasCompletedOnboarding: Bool
    @Published var menuBarMetric: MenuBarMetric
    @Published var refreshInterval: RefreshInterval
    @Published var currencyDisplayStyle: CurrencyDisplayStyle
    /// Absolute USD daily cost warning; `nil` = disabled.
    @Published var dailyCostWarning: Double?
    /// P95 latency warning in ms; `nil` = disabled.
    @Published var p95LatencyWarningMs: Double?
    /// Error-rate warning as fraction `0...1`; `nil` = disabled.
    @Published var errorRateWarning: Double?
    @Published var testConnectionMessage: String?
    @Published var isTestingConnection: Bool = false
    /// Toggle / draft reflecting launch-at-login enabled or user intent (e.g. awaiting approval).
    @Published var launchAtLoginEnabled: Bool = false
    /// Latest SMAppService-derived status for captions.
    @Published private(set) var launchAtLoginStatus: LaunchAtLoginStatus = .unavailable
    /// Optional caption under the launch-at-login toggle (approval / unavailable).
    @Published private(set) var launchAtLoginStatusCaption: String?
    /// Last error from toggling launch at login (cleared on success).
    @Published var launchAtLoginMessage: String?
    /// When true, post edge-triggered local notifications for threshold breaches. Default on.
    @Published var thresholdNotificationsEnabled: Bool = true
    /// Typed connection-test state bound to the exact draft revision tested;
    /// editing any field invalidates a stale result immediately.
    @Published private(set) var connectionTestState: ConnectionTestState = .idle
    /// Keychain access failure (unavailable/denied) distinct from absent credentials.
    @Published private(set) var keychainAccessIssue: String?
    /// Notification authorization as last resolved by the notifier.
    @Published private(set) var notificationPermissionGranted: Bool?
    /// Request-budget preset driving per-section cadences. Changing the preset
    /// changes section cadences immediately, so the timer's next wake (which is
    /// derived from them) is recomputed too (review item 8).
    @Published var requestBudget: RequestBudgetPreset {
        didSet {
            guard requestBudget != oldValue else { return }
            settings.requestBudget = requestBudget
            updateEstimatedDailyRequests()
            restartTimer()
        }
    }

    /// Draft fields for Settings / Onboarding forms.
    @Published var draftDisplayName: String = ""
    @Published var draftHost: String = ""
    @Published var draftPublicKey: String = ""
    @Published var draftSecretKey: String = ""
    /// Text drafts for optional warning thresholds (empty = off).
    @Published var draftDailyCostWarning: String = ""
    @Published var draftP95LatencyWarningMs: String = ""
    @Published var draftErrorRateWarningPercent: String = ""

    private let settings: SettingsStore
    private let keychain: KeychainStoreing
    private let api: LangfuseAPIClienting
    private let launchAtLogin: LaunchAtLoginControlling
    /// Injectable wall-clock (tests pin time; production uses `SystemClock`).
    private let clock: AppClock
    /// Local threshold-breach notifications (mockable in tests).
    private let notifier: ThresholdNotifying
    /// Session cache avoids repeated Keychain authorization prompts from
    /// credential checks, refreshes, and opening Settings.
    private var cachedSecretKey: String?
    private var refreshTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    /// Fires shortly after local midnight to roll the “today” metrics window.
    private var midnightTask: Task<Void, Never>?
    /// NSWorkspace did-wake observer token.
    private var wakeObserver: NSObjectProtocol?
    /// Bumped on each refresh start and connection save so stale in-flight work cannot apply.
    private var refreshGeneration: UInt64 = 0
    /// Session-scoped alerts whose breaches have been observed. Advanced at
    /// evaluation time; supersession logic uses this to decide transitions.
    private var activeThresholdAlerts: Set<ThresholdAlert> = []
    /// Alerts whose breach notification actually *posted*. Kept separately from
    /// observed edges: a pending post superseded by a newer refresh (still
    /// breached) must re-fire on the next evaluation, and a delivered alert
    /// must not re-fire while the breach persists. Delivery failures re-arm
    /// the edge (denied authorization keeps the alert pending, not delivered).
    private var deliveredThresholdAlerts: Set<ThresholdAlert> = []
    /// Alerts observed for a different connection context; re-armed on return.
    private var parkedThresholdAlerts: (context: QueryContext, alerts: Set<ThresholdAlert>)?
    /// Bumped on every save that changes connection identity or credentials.
    /// Threshold/display-name edits keep the data session intact.
    private var credentialRevision: UInt64 = 0
    /// Per-section schedules (cadence, backoff, 429 pauses) keyed by context.
    let scheduleStore: ScheduleStore
    /// Session cache of endpoint capabilities (v2 vs legacy) per context.
    let capabilityCache: CapabilityCache
    /// Serializes notification transitions so a slow authorization await cannot
    /// interleave deliveries from a superseded refresh or connection.
    private let notificationCoordinator = NotificationTransitionCoordinator()
    /// Extra delay after local midnight before forcing a day-boundary refresh.
    private static let midnightRefreshDelay: TimeInterval = 1
    /// Increments on every connection-draft keystroke; a test result is only
    /// shown for the exact revision it was started against.
    private var draftRevision: UInt64 = 0
    private var draftWatchers: [AnyCancellable] = []

    /// Invalidate a stale test result the moment any connection field changes.
    private func installDraftWatchers() {
        let invalidate: () -> Void = { [weak self] in
            guard let self else { return }
            self.draftRevision &+= 1
            if case .success = self.connectionTestState {
                self.connectionTestState = .idle
            }
            if case .failure = self.connectionTestState {
                self.connectionTestState = .idle
            }
        }
        draftWatchers = [
            $draftHost.dropFirst().sink { _ in invalidate() },
            $draftPublicKey.dropFirst().sink { _ in invalidate() },
            $draftSecretKey.dropFirst().sink { _ in invalidate() }
        ]
    }

    private func updateEstimatedDailyRequests() {
        // Metrics and activity draw from different server buckets and run on
        // different cadences; report them separately rather than summing one
        // misleading number.
        estimatedDailyMetricsRequests = sectionScheduler.estimatedDailyMetricsRequests
        estimatedDailyActivityRequests = Int((86_400 / RefreshPlanner.activityMinimumInterval).rounded())
    }

    /// Estimated steady-state Metrics requests/day for the current budget preset.
    @Published private(set) var estimatedDailyMetricsRequests: Int = 0
    /// Estimated steady-state activity (observations) requests/day at the
    /// activity cadence.
    @Published private(set) var estimatedDailyActivityRequests: Int = 0

    /// UI/compat alias: total estimated requests/day (metrics + activity).
    var estimatedDailyRequests: Int {
        estimatedDailyMetricsRequests + estimatedDailyActivityRequests
    }

    /// The query context for the current connection at this moment.
    func currentContext(now: Date? = nil) -> QueryContext {
        QueryContext(
            connection: connection,
            credentialRevision: credentialRevision,
            now: now ?? clock.now()
        )
    }

    /// Per-section scheduler derived from the current request-budget preset.
    var sectionScheduler: SectionScheduler {
        SectionScheduler(preset: requestBudget)
    }

    /// UI/compat alias: whichever path is currently paused (prefer metrics if both).
    var rateLimitedUntil: Date? {
        let now = clock.now()
        if let until = metricsRateLimitedUntil, until > now {
            return until
        }
        if let until = observationsRateLimitedUntil, until > now {
            return until
        }
        return metricsRateLimitedUntil ?? observationsRateLimitedUntil
    }

    init(
        settings: SettingsStore = SettingsStore(),
        keychain: KeychainStoreing = KeychainStore(),
        api: LangfuseAPIClienting = LangfuseAPIClient(),
        launchAtLogin: LaunchAtLoginControlling = SMAppServiceLaunchAtLoginController(),
        clock: AppClock = SystemClock(),
        startsAutomatically: Bool = false,
        scheduleStore: ScheduleStore = ScheduleStore(),
        capabilityCache: CapabilityCache = CapabilityCache(),
        notifier: ThresholdNotifying = {
            #if os(macOS) && canImport(UserNotifications)
            UserNotificationsThresholdNotifier()
            #else
            NoOpThresholdNotifier()
            #endif
        }()
    ) {
        self.settings = settings
        self.keychain = keychain
        self.api = api
        self.launchAtLogin = launchAtLogin
        self.clock = clock
        self.scheduleStore = scheduleStore
        self.capabilityCache = capabilityCache
        self.notifier = notifier

        let config = settings.loadConnection()
        self.connection = config
        self.hasCompletedOnboarding = settings.hasCompletedOnboarding
        self.menuBarMetric = settings.menuBarMetric
        self.refreshInterval = settings.refreshInterval
        self.currencyDisplayStyle = settings.currencyDisplayStyle
        self.dailyCostWarning = settings.dailyCostWarning
        self.p95LatencyWarningMs = settings.p95LatencyWarningMs
        self.errorRateWarning = settings.errorRateWarning
        self.thresholdNotificationsEnabled = settings.thresholdNotificationsEnabled
        self.requestBudget = settings.requestBudget
        syncDraftFromConnection()
        syncWarningDraftsFromSettings()
        loadSecretIntoDraft()
        reconcileLaunchAtLoginOnLaunch()
        updateEstimatedDailyRequests()
        installDraftWatchers()
        if startsAutomatically {
            onAppear()
        }
    }

    /// Demo/fixture model for UI snapshots and onboarding/settings interaction
    /// tests. Uses in-memory stores and a fixture API — no Keychain, network,
    /// notification, or launch-at-login side effects. Activate with the
    /// `-fixture <name>` launch argument; the snapshot is pre-populated so the
    /// popover renders realistic data immediately.
    static func fixture(_ name: String = "default") -> AppModel {
        let defaults = UserDefaults(suiteName: "langfuse.fixture.\(name)")!
        defaults.removePersistentDomain(forName: "langfuse.fixture.\(name)")
        let settings = SettingsStore(defaults: defaults)
        var config = settings.loadConnection()
        config.displayName = "Demo Project"
        config.hostString = "https://cloud.langfuse.com"
        config.publicKey = "pk-lf-demo"
        settings.saveConnection(config)
        settings.hasCompletedOnboarding = true
        settings.dailyCostWarning = 20

        let keychain = FixtureKeychainStore()
        try? keychain.setSecret(
            Data("sk-lf-demo".utf8),
            account: KeychainAccount.secretKey(connectionId: config.id)
        )
        let model = AppModel(
            settings: settings,
            keychain: keychain,
            api: FixtureAPIClient(),
            launchAtLogin: FixtureLaunchAtLogin(),
            clock: SystemClock(),
            scheduleStore: ScheduleStore(userDefaults: nil),
            capabilityCache: CapabilityCache()
        )
        model.seedFixtureSnapshot(name)
        return model
    }

    private func seedFixtureSnapshot(_ name: String) {
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let context = currentContext(now: now)
        var result = SectionedFetchResult(
            totals: DailyMetrics(
                totalCost: 12.46,
                totalTokens: 1_240_000,
                observationCount: 3_842,
                avgLatencyMs: 412,
                p95LatencyMs: 1_240,
                totalsRefreshedAt: now
            )
        )
        result.record(.success(.totals, attemptedAt: now))
        result.topModels = [
            ModelCost(name: "gpt-4o", cost: 7.20, inputTokens: 820_000, outputTokens: 96_000, totalTokens: 916_000, observationCount: 2_140),
            ModelCost(name: "claude-3-5-sonnet", cost: 3.86, inputTokens: 210_000, outputTokens: 64_000, totalTokens: 274_000, observationCount: 1_402),
            ModelCost(name: "gpt-4o-mini", cost: 1.40, inputTokens: 40_000, outputTokens: 10_000, totalTokens: 50_000, observationCount: 300)
        ]
        result.record(.success(.models, attemptedAt: now))
        result.health = HealthSample(
            errorCount: 23,
            totalObservations: 3_842,
            windowStart: today,
            windowEnd: today.addingTimeInterval(86_400),
            sampledAt: now
        )
        result.record(.success(.levels, attemptedAt: now))
        result.sparkline = (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset - 6, to: today)!
            let cost: Double? = [4.2, 6.1, 3.3, 9.8, 5.5, nil, 12.46][offset]
            return DailyCostPoint(day: day, cost: cost)
        }
        result.record(.success(.sparkline, attemptedAt: now))
        snapshot.applyFetchResult(result, hostString: context.normalizedHost, context: context, at: now)
        snapshot.lastActivityAt = now.addingTimeInterval(-180)
        snapshot.lastActivityRefreshedAt = now
        status = .ok
    }

    // MARK: - Lifecycle

    func onAppear() {
        installSystemWakeObserverIfNeeded()
        startMidnightRefreshLoop()
        if hasCompletedOnboarding, hasStoredCredentials {
            // First successful connection path after launch: force breakdown once.
            refresh(forceBreakdown: true)
            startTimer()
        }
    }

    /// Refresh after system wake when credentials exist. Reporting-day
    /// reconciliation happens even while paused (item 4); network requests only
    /// when the shared Metrics bucket is not paused.
    func handleSystemWake() {
        guard hasStoredCredentials else { return }
        reconcileReportingDayIfNeeded()
        let now = clock.now()
        guard RefreshPlanner.shouldRunAutomaticRefresh(
            now: now,
            rateLimitedUntil: metricsRateLimitedUntil
        ) else {
            return
        }
        // Planner decides whether breakdown is due (forceBreakdown: false).
        refresh(forceBreakdown: false)
    }

    /// Test seam: same path as `NSWorkspace.didWakeNotification`.
    func handleWakeForTesting() {
        handleSystemWake()
    }

    private func installSystemWakeObserverIfNeeded() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // Observer may fire off the main actor isolation boundary; hop explicitly.
            Task { @MainActor in
                self.handleSystemWake()
            }
        }
    }

    private func removeSystemWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    /// Schedule refresh at local midnight + small delay, then reschedule.
    func startMidnightRefreshLoop() {
        midnightTask?.cancel()
        midnightTask = Task { [weak self] in
            while !Task.isCancelled {
                let now = await MainActor.run { self?.clock.now() ?? Date() }
                let nextFire = Self.nextMidnightFireDate(after: now)
                let delay = max(nextFire.timeIntervalSince(now), 0)
                let nanoseconds = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    self?.performMidnightRefreshIfDue()
                }
            }
        }
    }

    /// Local midnight + small delay — pure helper for scheduling / tests.
    static func nextMidnightFireDate(after now: Date) -> Date {
        DateRangeCalculator.nextLocalMidnight(after: now).addingTimeInterval(midnightRefreshDelay)
    }

    /// Day-boundary handler: reconcile the reporting day even when the Metrics
    /// bucket is paused (yesterday's values must never linger as "Today" while
    /// a 429 pause extends past midnight); then force a full refresh when
    /// network work is allowed.
    func performMidnightRefreshIfDue() {
        guard hasStoredCredentials else { return }
        reconcileReportingDayIfNeeded()
        let fireNow = clock.now()
        guard RefreshPlanner.shouldRunAutomaticRefresh(
            now: fireNow,
            rateLimitedUntil: metricsRateLimitedUntil
        ) else {
            return
        }
        // Force breakdown so the new local day gets a full pack.
        refresh(forceBreakdown: true)
    }

    /// Roll the display to the current reporting day without any network work:
    /// when the stored snapshot belongs to an earlier day of the same
    /// connection, reset it so yesterday's sections cannot appear as today's.
    /// Called from midnight, wake, and every refresh dispatch.
    func reconcileReportingDayIfNeeded() {
        guard let existing = snapshot.context else { return }
        let now = clock.now()
        let current = QueryContext(
            connection: connection,
            credentialRevision: existing.credentialRevision,
            now: now
        )
        guard existing.isSameConnection(as: current), !existing.isCompatible(with: current) else {
            return
        }
        // Same connection, new reporting day: yesterday's data is not today's.
        snapshot = .empty
        isStale = false
    }

    /// Test seam for the midnight handler.
    func handleMidnightForTesting() {
        performMidnightRefreshIfDue()
    }

    func prepareSettingsForm() {
        syncDraftFromConnection()
        syncWarningDraftsFromSettings()
        draftSecretKey = cachedSecretKey ?? ""
        testConnectionMessage = nil
        connectionTestState = .idle
        launchAtLoginMessage = nil
        refreshLaunchAtLoginFromSystem()
        reconcileNotificationPermission()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Launch at login

    /// Re-read SMAppService status and align the toggle + caption (no register/unregister).
    func refreshLaunchAtLoginFromSystem() {
        let status = launchAtLogin.status
        launchAtLoginStatus = status
        launchAtLoginEnabled = Self.toggleValue(desired: settings.launchAtLoginDesired, status: status)
        launchAtLoginStatusCaption = Self.caption(for: status)
    }

    /// On cold launch: re-apply stored user intent when the system is out of sync.
    func reconcileLaunchAtLoginOnLaunch() {
        let desired = settings.launchAtLoginDesired
        var status = launchAtLogin.status

        if desired {
            switch status {
            case .disabled:
                do {
                    try launchAtLogin.setEnabled(true)
                    status = launchAtLogin.status
                    launchAtLoginMessage = nil
                } catch {
                    let mapped = AppError.map(error)
                    launchAtLoginMessage = mapped.errorDescription
                    // Keep desired; user may still need Login Items approval later.
                }
            case .enabled, .requiresApproval, .unavailable:
                break
            }
        } else if status == .enabled {
            do {
                try launchAtLogin.setEnabled(false)
                status = launchAtLogin.status
                launchAtLoginMessage = nil
            } catch {
                let mapped = AppError.map(error)
                launchAtLoginMessage = mapped.errorDescription
            }
        }

        launchAtLoginStatus = status
        launchAtLoginEnabled = Self.toggleValue(desired: desired, status: status)
        launchAtLoginStatusCaption = Self.caption(for: status)
    }

    /// Settings toggle handler: persist intent and call SMAppService.
    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        launchAtLoginMessage = nil
        do {
            try launchAtLogin.setEnabled(enabled)
            settings.launchAtLoginDesired = enabled
            let status = launchAtLogin.status
            launchAtLoginStatus = status
            // Prefer live status after success; if register leaves requiresApproval, keep toggle on.
            launchAtLoginEnabled = Self.toggleValue(desired: enabled, status: status)
            launchAtLoginStatusCaption = Self.caption(for: status)
        } catch {
            let mapped = AppError.map(error)
            launchAtLoginMessage = mapped.errorDescription
            // Revert toggle to system truth.
            refreshLaunchAtLoginFromSystem()
        }
    }

    private static func toggleValue(desired: Bool, status: LaunchAtLoginStatus) -> Bool {
        switch status {
        case .enabled:
            return true
        case .requiresApproval:
            // Still "on" from the user's perspective until they finish Login Items approval.
            return true
        case .disabled:
            return desired
        case .unavailable:
            return false
        }
    }

    private static func caption(for status: LaunchAtLoginStatus) -> String? {
        switch status {
        case .requiresApproval:
            return "Enable in System Settings → General → Login Items"
        case .unavailable:
            return "Launch at login is unavailable for this build."
        case .enabled, .disabled:
            return nil
        }
    }

    // MARK: - Credentials

    var hasStoredCredentials: Bool {
        connection.hasCredentialsShape && cachedSecretKey != nil
    }

    private func loadSecretIntoDraft() {
        let account = KeychainAccount.secretKey(connectionId: connection.id)
        do {
            guard let data = try keychain.getSecret(account: account),
                  let string = String(data: data, encoding: .utf8),
                  !string.isEmpty else {
                cachedSecretKey = nil
                draftSecretKey = ""
                keychainAccessIssue = nil
                return
            }
            cachedSecretKey = string
            draftSecretKey = string
            keychainAccessIssue = nil
        } catch {
            // Unavailable/denied Keychain access is not "no credentials": surface
            // it separately so Settings can offer a retry instead of acting as if
            // the secret were missing.
            cachedSecretKey = nil
            draftSecretKey = ""
            keychainAccessIssue = AppError.map(error).errorDescription
                ?? "Keychain access failed."
        }
    }

    /// Re-attempt reading the secret after a Keychain access failure.
    func retryKeychainAccess() {
        loadSecretIntoDraft()
    }

    /// Forget this connection entirely: remove its Keychain secret and every
    /// locally cached value (snapshot, schedules, capabilities, alert edges),
    /// then return to onboarding.
    func disconnect() {
        let account = KeychainAccount.secretKey(connectionId: connection.id)
        try? keychain.deleteSecret(account: account)
        let context = currentContext()
        scheduleStore.reset(context: context)
        capabilityCache.reset()

        cachedSecretKey = nil
        snapshot = .empty
        isStale = false
        status = .idle
        lastErrorMessage = nil
        metricsRateLimitedUntil = nil
        observationsRateLimitedUntil = nil

        let alertsToClear = activeThresholdAlerts.union(deliveredThresholdAlerts)
        if !alertsToClear.isEmpty {
            let toClear = Array(alertsToClear)
            activeThresholdAlerts = []
            deliveredThresholdAlerts = []
            let coordinator = notificationCoordinator
            Task { [weak self] in
                guard let self else { return }
                await coordinator.run {
                    await self.notifier.clearAlerts(toClear)
                }
            }
        }
        parkedThresholdAlerts = nil

        settings.hasCompletedOnboarding = false
        hasCompletedOnboarding = false

        refreshGeneration &+= 1
        refreshTask?.cancel()
        timerTask?.cancel()

        draftDisplayName = connection.displayName
        draftHost = connection.hostString
        draftPublicKey = connection.publicKey
        draftSecretKey = ""
        keychainAccessIssue = nil
    }

    private func syncDraftFromConnection() {
        draftDisplayName = connection.displayName
        draftHost = connection.hostString
        draftPublicKey = connection.publicKey
    }

    private func syncWarningDraftsFromSettings() {
        draftDailyCostWarning = Self.optionalDoubleDraft(dailyCostWarning)
        draftP95LatencyWarningMs = Self.optionalDoubleDraft(p95LatencyWarningMs)
        if let fraction = errorRateWarning {
            // UI edits percent 0–100; storage is fraction 0...1.
            draftErrorRateWarningPercent = Self.optionalDoubleDraft(fraction * 100)
        } else {
            draftErrorRateWarningPercent = ""
        }
    }

    private static func optionalDoubleDraft(_ value: Double?) -> String {
        guard let value else { return "" }
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        // Prefer a short stable decimal representation for form fields.
        let formatted = String(format: "%.4f", value)
        var s = formatted
        while s.last == "0" { s.removeLast() }
        if s.last == "." { s.removeLast() }
        return s
    }

    /// Parse optional numeric draft: empty/whitespace → nil (disabled). Invalid non-empty → throws.
    private static func parseOptionalThreshold(_ raw: String, field: String) throws -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard let value = Double(trimmed), value.isFinite, value >= 0 else {
            throw AppError.invalidInput("Invalid \(field). Enter a non-negative number, or leave blank to disable.")
        }
        return value
    }

    func saveSettings() throws {
        let name = draftDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = draftHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let publicKey = draftPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = draftSecretKey

        _ = try HostURLNormalizer.normalize(host)

        guard !publicKey.isEmpty else {
            throw AppError.missingCredentials
        }
        guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.missingCredentials
        }

        let costWarning = try Self.parseOptionalThreshold(draftDailyCostWarning, field: "daily cost warning")
        let p95Warning = try Self.parseOptionalThreshold(draftP95LatencyWarningMs, field: "P95 latency warning")
        let errorPercent = try Self.parseOptionalThreshold(draftErrorRateWarningPercent, field: "error rate warning")
        let errorFraction: Double?
        if let errorPercent {
            guard errorPercent <= 100 else {
                throw AppError.invalidInput("Error rate warning must be between 0 and 100 percent, or blank to disable.")
            }
            errorFraction = errorPercent / 100
        } else {
            errorFraction = nil
        }

        var config = connection
        if name.isEmpty {
            config.displayName = "Langfuse"
        } else {
            config.displayName = name
        }
        config.hostString = host
        config.publicKey = publicKey

        // Distinguish connection edits from preference-only edits: a threshold
        // or display-name save must not rewrite Keychain, invalidate the data
        // session, or spend analytics quota on a refresh.
        let oldContext = QueryContext(
            connection: connection,
            credentialRevision: credentialRevision,
            now: clock.now()
        )
        let newContext = QueryContext(
            connection: config,
            credentialRevision: credentialRevision,
            now: clock.now()
        )
        let credentialsChanged = secret != cachedSecretKey
        let connectionIdentityChanged =
            oldContext.normalizedHost != newContext.normalizedHost
            || oldContext.publicKey != newContext.publicKey
            || credentialsChanged
        let warningsChanged =
            costWarning != dailyCostWarning
            || p95Warning != p95LatencyWarningMs
            || errorFraction != errorRateWarning
        let displayChanged = config.displayName != connection.displayName

        // Keychain first, and only when the secret actually changed: if the
        // write fails, UserDefaults / in-memory connection stay unchanged.
        // The public key is an identifier, not a secret, and is persisted with the connection.
        if credentialsChanged {
            let secretAccount = KeychainAccount.secretKey(connectionId: config.id)
            try keychain.setSecret(Data(secret.utf8), account: secretAccount)
            cachedSecretKey = secret
        }

        if connectionIdentityChanged {
            credentialRevision &+= 1
        }

        settings.saveConnection(config)
        settings.menuBarMetric = menuBarMetric
        settings.refreshInterval = refreshInterval
        settings.currencyDisplayStyle = currencyDisplayStyle
        settings.dailyCostWarning = costWarning
        settings.p95LatencyWarningMs = p95Warning
        settings.errorRateWarning = errorFraction
        connection = config
        dailyCostWarning = costWarning
        p95LatencyWarningMs = p95Warning
        errorRateWarning = errorFraction

        settings.hasCompletedOnboarding = true
        hasCompletedOnboarding = true

        if connectionIdentityChanged {
            // New identity: drop the previous connection's display state so a
            // failed refresh can never show project A's values under project B.
            snapshot = .empty
            isStale = false
            metricsRateLimitedUntil = nil
            observationsRateLimitedUntil = nil
            lastErrorMessage = nil
            rescheduleAlertsForNewConnection(oldContext: oldContext)
            testConnectionMessage = "Saved."
            restartTimer()
            invalidateAndRefresh(forceBreakdown: true)
        } else if warningsChanged || displayChanged {
            // Preference-only save: re-evaluate alert edges against the new
            // thresholds without any analytics request or credential write.
            testConnectionMessage = "Saved."
            if warningsChanged {
                processThresholdNotifications(generation: refreshGeneration)
            }
        } else {
            testConnectionMessage = "Saved."
        }
    }

    /// Move alert edges to the new connection: park alerts observed for the old
    /// context (restored if the user returns) and clear posted notifications so
    /// project A's breach banner cannot linger under project B.
    private func rescheduleAlertsForNewConnection(oldContext: QueryContext) {
        let alertsToMove = activeThresholdAlerts.union(deliveredThresholdAlerts)
        if !alertsToMove.isEmpty {
            parkedThresholdAlerts = (oldContext, alertsToMove)
            let toClear = Array(alertsToMove)
            activeThresholdAlerts = []
            deliveredThresholdAlerts = []
            let coordinator = notificationCoordinator
            Task { [weak self] in
                guard let self else { return }
                await coordinator.run {
                    await self.notifier.clearAlerts(toClear)
                }
            }
        }
    }

    // MARK: - Test connection

    func testConnection() {
        guard !isTestingConnection else { return }
        isTestingConnection = true
        testConnectionMessage = "Testing…"
        let revision = draftRevision
        connectionTestState = .testing(revision: revision)

        let host = draftHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let publicKey = draftPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = draftSecretKey

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try HostURLNormalizer.normalize(host)
                guard !publicKey.isEmpty, !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw AppError.missingCredentials
                }
                try await self.api.testConnection(host: host, publicKey: publicKey, secretKey: secret)
                await MainActor.run {
                    guard self.draftRevision == revision else {
                        // Fields changed while testing: never show success for a
                        // draft that no longer exists.
                        self.isTestingConnection = false
                        return
                    }
                    self.connectionTestState = .success(revision: revision)
                    self.testConnectionMessage = "Connection successful."
                    self.isTestingConnection = false
                }
            } catch {
                let mapped = AppError.map(error)
                await MainActor.run {
                    guard self.draftRevision == revision else {
                        self.isTestingConnection = false
                        return
                    }
                    self.connectionTestState = .failure(
                        revision: revision,
                        message: mapped.errorDescription ?? "Connection failed."
                    )
                    self.testConnectionMessage = mapped.errorDescription ?? "Connection failed."
                    self.isTestingConnection = false
                }
            }
        }
    }

    // MARK: - Refresh

    /// Cancel any in-flight refresh, bump generation so stale results are ignored, then refresh.
    func invalidateAndRefresh(forceBreakdown: Bool = true) {
        // refresh() cancels + bumps generation; clear handle so a new Task is always installed.
        refreshTask?.cancel()
        refreshTask = nil
        refresh(forceBreakdown: forceBreakdown)
    }

    /// Manual Refresh button path: always totals + breakdown.
    func refresh() {
        refresh(forceBreakdown: true)
    }

    /// - Parameter forceBreakdown: When true (manual / save / launch), breakdown
    ///   sections ignore their cadence (backoff and bucket pauses still apply).
    func refresh(forceBreakdown: Bool) {
        // Always cancel previous work and bump generation first so stale results cannot apply,
        // even if this call bails out on missing credentials.
        refreshTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration

        guard let secret = cachedSecretKey, connection.hasCredentialsShape else {
            status = .error(AppError.missingCredentials.errorDescription ?? "Missing credentials")
            return
        }

        status = .loading
        lastErrorMessage = nil

        let host = connection.hostString
        let publicKey = connection.publicKey
        let now = clock.now()
        let context = currentContext(now: now)

        // Day rollover: a new reporting day starts from an empty display, so
        // yesterday's sections can never linger as "today" (e.g. failed levels
        // at 00:01 must not show yesterday's errors under today's totals).
        if let existing = snapshot.context, !existing.isCompatible(with: context) {
            if existing.isSameConnection(as: context) {
                snapshot = .empty
            }
        }

        // Authoritative shared Metrics-bucket pause: every entry point —
        // manual refresh, launch, midnight, and forced saves included — honors
        // the latest outstanding deadline. A 429 on any metrics request for
        // this connection exhausted a bucket shared by all of them; "Retry
        // now" must not bypass it.
        if let pausedUntil = scheduleStore.metricsBucketPausedUntil(context: context, now: now) {
            if metricsRateLimitedUntil.map({ pausedUntil > $0 }) ?? true {
                metricsRateLimitedUntil = pausedUntil
            }
            status = .rateLimited(until: pausedUntil)
            lastErrorMessage = ConnectionStatus.rateLimited(until: pausedUntil).label
            if snapshot.refreshedAt != .distantPast {
                isStale = true
            }
            return
        }

        // Per-section scheduling: each section is fetched on its own cadence and
        // paused independently on 429/backoff. A forced refresh (manual / save /
        // launch / midnight) always re-fetches totals so the action has a visible
        // effect; breakdown sections join unless they are under backoff.
        let schedules = scheduleStore.schedules(for: context)
        let dueSections: Set<MetricsQuerySection>
        if forceBreakdown {
            // Manual / save / launch / midnight: fetch every section not under
            // retry backoff (the shared bucket pause above already gated all
            // metrics work), and always re-fetch totals.
            dueSections = Set(MetricsQuerySection.allCases).filter { section in
                let schedule = schedules[section] ?? SectionSchedule()
                return now >= schedule.nextEligibleAttempt
            }.union([.totals])
        } else {
            // Automatic tick: the scheduler decides each section by its own
            // cadence and eligibility — nothing is forced.
            dueSections = sectionScheduler.dueSections(
                now: now,
                schedules: schedules,
                force: []
            )
        }

        guard !dueSections.isEmpty else {
            finishRefreshCancelled()
            return
        }

        refreshTask = Task { [weak self] in
            guard let self else { return }
            let result: SectionedFetchResult
            do {
                result = try await self.api.fetchMetricsSections(
                    host: host,
                    publicKey: publicKey,
                    secretKey: secret,
                    context: context,
                    sections: dueSections,
                    now: now,
                    capabilities: self.capabilityCache
                )
            } catch {
                let mapped = AppError.map(error)
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    if case .cancelled = mapped {
                        self.finishRefreshCancelled()
                        return
                    }
                    // Whole-pass failure (e.g. cancelled endpoint selection). Treat
                    // like a totals failure of the same class.
                    self.applyFetchFailure(mapped, context: context, attemptedAt: now)
                }
                return
            }

            if result.isCancelled {
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    self.finishRefreshCancelled()
                }
                return
            }

            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
                guard self.currentContext().isCompatible(with: context) else { return }
                self.applySectionedResult(result, context: context, generation: generation)
            }

            // Best-effort companion: latest activity alongside totals.
            // Failure must not invalidate metrics already applied above.
            if dueSections.contains(.totals) {
                await self.applyLatestActivityBestEffort(
                    host: host,
                    publicKey: publicKey,
                    secretKey: secret,
                    context: context,
                    generation: generation
                )
            }
        }
    }

    /// Merge a per-section fetch result into the snapshot and schedules.
    /// Every outcome is applied to the schedules exactly once. A failed totals
    /// section is reported separately, but successful secondary sections still
    /// merge — their values were fetched and are valid even when totals failed
    /// (item 7 of the September 9 review).
    private func applySectionedResult(
        _ result: SectionedFetchResult,
        context: QueryContext,
        generation: UInt64
    ) {
        let appliedAt = clock.now()

        for outcome in result.outcomes.values {
            scheduleStore.apply(outcome, context: context, scheduler: sectionScheduler, at: appliedAt)
        }

        // Shared-bucket pause propagation: the latest outstanding 429 deadline
        // pauses every metrics request for this connection until it expires.
        var passRecordedPause = false
        if let until = result.rateLimitedUntil, until > appliedAt {
            scheduleStore.recordMetricsBucketPause(until: until, context: context)
            if metricsRateLimitedUntil.map({ until > $0 }) ?? true {
                metricsRateLimitedUntil = until
            }
            passRecordedPause = true
        }

        // Merge every section that actually produced a value, regardless of
        // the totals outcome. `applyFetchResult` only touches sections whose
        // values are present, so a failed totals leaves existing totals intact
        // while successful models/levels/chart values land.
        snapshot.applyFetchResult(result, hostString: context.normalizedHost, context: context, at: appliedAt)

        if let totalsOutcome = result.outcome(for: .totals), let error = totalsOutcome.error {
            // Required totals failure: report it (status/staleness) without
            // discarding the secondary values merged above. The outcome was
            // already applied to its schedule in the loop.
            reportTotalsFailure(error, context: context, attemptedAt: totalsOutcome.attemptedAt)
            return
        }

        // A successful totals request proved the bucket is working again —
        // unless a secondary section in the same pass just drew a new 429
        // from the same shared bucket.
        if result.outcome(for: .totals)?.succeeded == true, !passRecordedPause {
            scheduleStore.clearMetricsBucketPause(context: context)
            if metricsRateLimitedUntil.map({ clock.now() >= $0 }) ?? true {
                metricsRateLimitedUntil = nil
            }
        } else if let until = result.rateLimitedUntil {
            metricsRateLimitedUntil = until
        } else if !result.requestedBreakdown {
            metricsRateLimitedUntil = nil
        }

        isStale = false
        status = .ok
        lastErrorMessage = nil
        // Edge-triggered local notifications for threshold breaches (session-scoped).
        processThresholdNotifications(generation: generation)
    }

    /// Status/staleness reporting for a failed required-totals section. The
    /// schedule application happens in `applySectionedResult`'s loop; this
    /// only updates user-facing state.
    private func reportTotalsFailure(_ mapped: AppError, context: QueryContext, attemptedAt: Date) {
        if case .rateLimited(let retryAfter) = mapped {
            let until = retryAfter ?? clock.now().addingTimeInterval(RetryAfterParser.defaultPause)
            if snapshot.refreshedAt != .distantPast {
                isStale = true
            }
            status = .rateLimited(until: until)
            lastErrorMessage = ConnectionStatus.rateLimited(until: until).label
            return
        }
        if mapped.isOfflineLike {
            if snapshot.refreshedAt != .distantPast {
                isStale = true
            }
            status = .offline
            lastErrorMessage = ConnectionStatus.offline.label
            return
        }
        if snapshot.refreshedAt != .distantPast {
            isStale = true
        }
        status = .error(mapped.errorDescription ?? "Refresh failed")
        lastErrorMessage = mapped.errorDescription
    }

    /// Required-path failure handling: 429 pauses, offline, or error; the last
    /// successful snapshot stays on screen and is marked stale.
    private func applyFetchFailure(_ mapped: AppError, context: QueryContext, attemptedAt: Date) {
        if case .rateLimited(let retryAfter) = mapped {
            let until = retryAfter ?? clock.now().addingTimeInterval(RetryAfterParser.defaultPause)
            metricsRateLimitedUntil = until
            scheduleStore.recordMetricsBucketPause(until: until, context: context)
            scheduleStore.apply(
                .failure(.totals, attemptedAt: attemptedAt, error: mapped, rateLimitedUntil: until),
                context: context,
                scheduler: sectionScheduler,
                at: clock.now()
            )
            if snapshot.refreshedAt != .distantPast {
                isStale = true
            }
            status = .rateLimited(until: until)
            lastErrorMessage = ConnectionStatus.rateLimited(until: until).label
            return
        }
        if case .cancelled = mapped {
            finishRefreshCancelled()
            return
        }
        scheduleStore.apply(
            .failure(.totals, attemptedAt: attemptedAt, error: mapped),
            context: context,
            scheduler: sectionScheduler,
            at: clock.now()
        )
        if mapped.isOfflineLike {
            if snapshot.refreshedAt != .distantPast {
                isStale = true
            }
            status = .offline
            lastErrorMessage = ConnectionStatus.offline.label
            return
        }
        if snapshot.refreshedAt != .distantPast {
            isStale = true
        }
        status = .error(mapped.errorDescription ?? "Refresh failed")
        lastErrorMessage = mapped.errorDescription
    }

    /// Fetch latest activity; never clears metrics. On 429, pause activity path only.
    private func applyLatestActivityBestEffort(
        host: String,
        publicKey: String,
        secretKey: String,
        context: QueryContext,
        generation: UInt64
    ) async {
        // Skip while the observations bucket is paused, or when this server has
        // no core-only activity endpoint (never fall back to content-bearing APIs).
        let skip: Bool = await MainActor.run {
            if self.snapshot.activityUnavailable { return true }
            return !RefreshPlanner.shouldRunAutomaticRefresh(
                now: self.clock.now(),
                rateLimitedUntil: self.observationsRateLimitedUntil
            )
        }
        if skip { return }

        do {
            let activity = try await api.fetchActivityCore(
                host: host,
                publicKey: publicKey,
                secretKey: secretKey,
                capabilities: capabilityCache,
                context: context
            )
            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
                guard self.currentContext().isCompatible(with: context) else { return }
                var next = self.snapshot
                switch activity {
                case .fetched(let activityAt):
                    // Successful fetch: stamp refresh time even when the window is empty (nil activity).
                    next.lastActivityAt = activityAt
                    next.lastActivityRefreshedAt = self.clock.now()
                    next.activityUnavailable = false
                    self.observationsRateLimitedUntil = nil
                case .unsupported:
                    next.lastActivityAt = nil
                    next.lastActivityRefreshedAt = nil
                    next.activityUnavailable = true
                }
                self.snapshot = next
            }
        } catch {
            let mapped = AppError.map(error)
            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
                guard self.currentContext().isCompatible(with: context) else { return }
                if case .cancelled = mapped {
                    return
                }
                if case .rateLimited(let retryAfter) = mapped {
                    let until = retryAfter ?? self.clock.now().addingTimeInterval(RetryAfterParser.defaultPause)
                    self.observationsRateLimitedUntil = until
                    // Metrics already applied; do NOT mark totals stale or flip status off .ok.
                    // Soft caption via rateLimitCaption / activityRateLimitCaption.
                    return
                }
                // Soft-fail: keep previous lastActivityAt; leave status .ok from metrics.
                // Never flip isStale from activity errors.
            }
        }
    }

    private func finishRefreshCancelled() {
        if case .loading = status {
            if let until = metricsRateLimitedUntil, clock.now() < until {
                status = .rateLimited(until: until)
            } else if snapshot.refreshedAt == .distantPast {
                status = .idle
            } else if isStale {
                if lastErrorMessage == ConnectionStatus.offline.label {
                    status = .offline
                } else {
                    status = .error(lastErrorMessage ?? "Stale")
                }
            } else {
                status = .ok
            }
        }
    }

    // MARK: - Timer

    /// One scheduling authority: the timer wakes at the next operation that is
    /// actually due — any section whose cadence or backoff elapses next, or any
    /// shared-bucket pause expiring — never later than the user's refresh
    /// interval. This keeps a slow interval preset from starving a fast budget
    /// preset and vice versa (review item 8).
    func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay: TimeInterval = await MainActor.run { self?.nextTimerWakeInterval() ?? .infinity }
                guard delay.isFinite, delay > 0 else {
                    // Nothing due yet (e.g. no credentials): re-check later at
                    // the user interval.
                    let fallback = await MainActor.run { self?.refreshInterval.timeInterval ?? 1_800 }
                    try? await Task.sleep(nanoseconds: UInt64(fallback * 1_000_000_000))
                    continue
                }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    self?.performAutomaticTimerTick()
                }
            }
        }
    }

    /// Seconds until the next due operation, capped at the refresh interval.
    /// While the shared bucket is paused, the pause expiry is the only due
    /// operation — sections "due" under the pause cannot run until it lifts.
    /// Returns nil when nothing can ever come due (no credentials).
    func nextTimerWakeInterval(now: Date? = nil) -> TimeInterval? {
        let at = now ?? clock.now()
        let cap = refreshInterval.timeInterval
        let context = currentContext(now: at)

        // An active pause expiry is the wake time: everything else is gated.
        if let pausedUntil = metricsRateLimitedUntil ?? scheduleStore.metricsBucketPausedUntil(context: context, now: at) {
            return min(max(pausedUntil.timeIntervalSince(at), 0), cap)
        }

        let schedules = scheduleStore.schedules(for: context)
        var candidates: [TimeInterval] = []
        for section in MetricsQuerySection.allCases {
            let schedule = schedules[section] ?? SectionSchedule()
            if schedule.consecutiveFailures > 0 {
                // A failing section retries as soon as its backoff elapses.
                candidates.append(schedule.nextEligibleAttempt.timeIntervalSince(at))
            } else if let lastSuccess = schedule.lastSuccess {
                let due = lastSuccess.addingTimeInterval(sectionScheduler.interval(for: section))
                candidates.append(due.timeIntervalSince(at))
            } else {
                // Never fetched: due immediately.
                candidates.append(0)
            }
        }
        let nextDue = candidates.filter { $0 >= 0 }.min() ?? cap
        return min(max(nextDue, 0), cap)
    }

    /// One automatic timer iteration: pause while the metrics bucket is paused;
    /// otherwise fetch the sections the scheduler says are due.
    func performAutomaticTimerTick() {
        reconcileReportingDayIfNeeded()
        let now = clock.now()
        guard RefreshPlanner.shouldRunAutomaticRefresh(
            now: now,
            rateLimitedUntil: metricsRateLimitedUntil
        ) else {
            return
        }
        refresh(forceBreakdown: false)
    }

    /// Test seam: drive one timer tick without sleeping.
    func timerTickForTesting() {
        performAutomaticTimerTick()
    }

    func restartTimer() {
        startTimer()
    }

    func applyRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
        settings.refreshInterval = interval
        restartTimer()
    }

    func applyMenuBarMetric(_ metric: MenuBarMetric) {
        menuBarMetric = metric
        settings.menuBarMetric = metric
    }

    func applyCurrencyDisplayStyle(_ style: CurrencyDisplayStyle) {
        currencyDisplayStyle = style
        settings.currencyDisplayStyle = style
    }

    /// Settings toggle: persist preference; request authorization lazily when enabling.
    func applyThresholdNotificationsEnabled(_ enabled: Bool) {
        thresholdNotificationsEnabled = enabled
        settings.thresholdNotificationsEnabled = enabled
        if enabled {
            // Reconcile live permission (the user may have changed it in System
            // Settings since the process cached an answer), publish it, then
            // evaluate the current snapshot so an already-breached metric
            // notifies once.
            Task { [weak self] in
                guard let self else { return }
                let granted = await self.notifier.reconcileAuthorization()
                await MainActor.run {
                    self.notificationPermissionGranted = granted
                    self.processThresholdNotifications(generation: self.refreshGeneration)
                }
            }
        } else {
            // Reset session edge state so re-enabling can fire again for current breaches.
            let toClear = Array(activeThresholdAlerts.union(deliveredThresholdAlerts))
            activeThresholdAlerts = []
            deliveredThresholdAlerts = []
            if !toClear.isEmpty {
                let coordinator = notificationCoordinator
                Task { [weak self] in
                    guard let self else { return }
                    await coordinator.run {
                        await self.notifier.clearAlerts(toClear)
                    }
                }
            }
        }
    }

    /// Refresh the live notification authorization (e.g. when the app activates)
    /// so a System Settings change is picked up without a restart. The resolved
    /// grant/deny is published so the Settings permission notice reflects the
    /// real system state (item 10 of the September 9 review).
    func reconcileNotificationPermission() {
        guard thresholdNotificationsEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            let granted = await self.notifier.reconcileAuthorization()
            await MainActor.run {
                self.notificationPermissionGranted = granted
            }
        }
    }

    // MARK: - Threshold notifications (edge-triggered)

    /// Diff current warnings vs session-active set; fire / clear via injected notifier.
    /// In-app badges always use `thresholdWarnings` independently of this path.
    /// Transitions are serialized through `notificationCoordinator`; the
    /// generation, connection context, *and the enabled preference* are
    /// revalidated after every suspension point (the authorization prompt can
    /// be arbitrarily slow — long enough for the user to disable notifications
    /// or switch connections meanwhile).
    private func processThresholdNotifications(generation: UInt64) {
        guard thresholdNotificationsEnabled else { return }

        let warnings = thresholdWarnings
        // Transitions diff against *delivered* alerts, not merely observed ones:
        // a superseded pending post (breach observed, notification never
        // delivered) must re-derive as a fire on the next evaluation instead of
        // being silently swallowed by an edge that was already consumed.
        let result = ThresholdAlertEvaluator.transitions(
            previous: deliveredThresholdAlerts,
            warnings: warnings
        )
        activeThresholdAlerts = result.active

        guard !result.fire.isEmpty || !result.clear.isEmpty else { return }

        let context = currentContext()
        // Capture sanitized content on MainActor before hopping into async delivery.
        let firePayloads: [(ThresholdAlert, String, String)] = result.fire.map { alert in
            let content = Self.notificationContent(
                for: alert,
                metrics: snapshot.metrics,
                dailyCostWarning: dailyCostWarning,
                p95LatencyWarningMs: p95LatencyWarningMs,
                errorRateWarning: errorRateWarning,
                currencyStyle: currencyDisplayStyle
            )
            return (alert, content.title, content.body)
        }
        let clearList = result.clear
        let coordinator = notificationCoordinator

        Task { [weak self] in
            guard let self else { return }
            await coordinator.run {
                // Drop superseded work after a newer refresh / invalidate.
                let stillCurrent = await MainActor.run {
                    guard self.thresholdNotificationsEnabled else { return false }
                    return generation == self.refreshGeneration
                        && self.currentContext().isCompatible(with: context)
                }
                guard stillCurrent else { return }

                if !firePayloads.isEmpty {
                    let granted = await self.notifier.requestAuthorizationIfNeeded()
                    // The authorization await can be arbitrarily slow (user prompt);
                    // re-validate generation, context, AND the enabled preference
                    // before delivering anything — disabling notifications must
                    // stop a pending post, not just future ones.
                    let stillValid = await MainActor.run {
                        guard self.thresholdNotificationsEnabled else { return false }
                        return generation == self.refreshGeneration
                            && self.currentContext().isCompatible(with: context)
                    }
                    guard stillValid else { return }
                    // Publish the resolved permission so Settings' notice shows
                    // the actual system state (item 10).
                    await MainActor.run {
                        self.notificationPermissionGranted = granted
                    }
                    guard granted else {
                        // Denied: silent no-op for posts; in-app badges remain via
                        // thresholdWarnings. Recovered alerts are still cleared.
                        if !clearList.isEmpty {
                            await self.notifier.clearAlerts(clearList)
                        }
                        return
                    }
                    for (alert, title, body) in firePayloads {
                        await self.notifier.postAlert(alert, title: title, body: body)
                    }
                    // Delivery actually happened: record it so the edge is
                    // consumed. Everything else stays pending — the next
                    // evaluation (even with unchanged data) re-derives the
                    // fire list and retries the delivery.
                    await MainActor.run {
                        for (alert, _, _) in firePayloads {
                            self.deliveredThresholdAlerts.insert(alert)
                        }
                    }
                }
                if !clearList.isEmpty {
                    await self.notifier.clearAlerts(clearList)
                    await MainActor.run {
                        for alert in clearList {
                            self.deliveredThresholdAlerts.remove(alert)
                        }
                    }
                }
            }
        }
    }

    /// Pure content builder (unit-tested via AppModel refresh paths). No secrets.
    nonisolated static func notificationContent(
        for alert: ThresholdAlert,
        metrics: DailyMetrics,
        dailyCostWarning: Double?,
        p95LatencyWarningMs: Double?,
        errorRateWarning: Double?,
        currencyStyle: CurrencyDisplayStyle
    ) -> (title: String, body: String) {
        switch alert {
        case .cost:
            let current = Formatters.formatCost(metrics.totalCost, style: currencyStyle)
            let threshold = Formatters.formatCost(dailyCostWarning, style: currencyStyle)
            return (
                "Daily cost above threshold",
                "Today’s cost \(current) exceeds \(threshold)."
            )
        case .p95Latency:
            let currentMs = Self.formatWholeMs(metrics.p95LatencyMs)
            let thresholdMs = Self.formatWholeMs(p95LatencyWarningMs)
            return (
                "P95 latency above threshold",
                "P95 latency \(currentMs) ms exceeds \(thresholdMs) ms."
            )
        case .errorRate:
            let currentPct = Self.formatPercentPoints(metrics.errorRate)
            let thresholdPct = Self.formatPercentPoints(errorRateWarning)
            return (
                "Error rate above threshold",
                "Error rate \(currentPct)% exceeds \(thresholdPct)%."
            )
        }
    }

    private nonisolated static func formatWholeMs(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.0f", value.rounded())
    }

    /// Fraction `0...1` → percent points string without a trailing `%` (caller adds unit).
    private nonisolated static func formatPercentPoints(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "—" }
        return String(format: "%.1f", fraction * 100)
    }

    // MARK: - Actions

    func openLangfuseInBrowser() {
        let host = connection.hostString
        guard let url = try? HostURLNormalizer.normalize(host) else {
            if let fallback = URL(string: host) {
                NSWorkspace.shared.open(fallback)
            }
            return
        }
        NSWorkspace.shared.open(url)
    }

    func quit() {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        timerTask?.cancel()
        midnightTask?.cancel()
        removeSystemWakeObserver()
        NSApp.terminate(nil)
    }

    // MARK: - Display helpers

    var isRateLimited: Bool {
        if case .rateLimited = status { return true }
        if let until = metricsRateLimitedUntil, clock.now() < until { return true }
        return false
    }

    var isActivityRateLimited: Bool {
        if let until = observationsRateLimitedUntil, clock.now() < until { return true }
        return false
    }

    /// Caption for metrics 429, or activity-only 429 when metrics are healthy.
    var rateLimitCaption: String? {
        if isRateLimited {
            return "Rate limited — retrying later"
        }
        if isActivityRateLimited {
            return "Activity paused (rate limited)"
        }
        return nil
    }

    /// Caption when totals came from the cost-only compatibility fallback.
    var compatibilityDegradedCaption: String? {
        guard snapshot.compatibilityDegraded else { return nil }
        return "Limited metrics — server doesn't support the full v2 query (cost only)"
    }

    /// Active threshold breaches for the current snapshot (pure eval of stored thresholds).
    var thresholdWarnings: ThresholdWarnings {
        ThresholdEvaluator.evaluate(
            metrics: snapshot.metrics,
            dailyCostWarning: dailyCostWarning,
            p95LatencyWarningMs: p95LatencyWarningMs,
            errorRateWarning: errorRateWarning
        )
    }

    var hasAnyThresholdWarning: Bool {
        thresholdWarnings.anyBreached
    }

    var menuBarTitle: String {
        switch menuBarMetric {
        case .cost:
            if snapshot.refreshedAt == .distantPast {
                return "—"
            }
            return Formatters.formatCost(resolvedTodayCost, style: currencyDisplayStyle)
        case .tokens:
            if snapshot.refreshedAt == .distantPast {
                return "—"
            }
            return Formatters.formatCompactCount(snapshot.metrics.totalTokens)
        case .observations:
            if snapshot.refreshedAt == .distantPast {
                return "—"
            }
            return Formatters.formatCompactCount(snapshot.metrics.observationCount)
        case .icon:
            return ""
        }
    }

    /// Today's cost with empty days resolved: a successful fetch that found
    /// zero observations is a real $0.00, not missing data ("—").
    var resolvedTodayCost: Double? {
        if let cost = snapshot.todayCost { return cost }
        if let observations = snapshot.metrics.observationCount, observations == 0 { return 0 }
        return nil
    }

    /// True when the last fetch succeeded and today simply has no usage yet.
    var isTodayEmpty: Bool {
        guard snapshot.refreshedAt != .distantPast else { return false }
        guard let observations = snapshot.metrics.observationCount else { return false }
        return observations == 0
    }

    var costDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatCost(resolvedTodayCost, style: currencyDisplayStyle)
    }

    var tokensDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatCompactCount(snapshot.metrics.totalTokens)
    }

    var observationsDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatCompactCount(snapshot.metrics.observationCount)
    }

    var avgLatencyDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatLatencyMs(snapshot.metrics.avgLatencyMs)
    }

    var p95LatencyDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatLatencyMs(snapshot.metrics.p95LatencyMs)
    }

    var errorCountDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        // nil means level query unavailable — show placeholder, not zero.
        return Formatters.formatIntegerCount(snapshot.metrics.errorCount)
    }

    var errorRateDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatPercent(snapshot.metrics.errorRate)
    }

    var hasErrors: Bool {
        guard let count = snapshot.metrics.errorCount else { return false }
        return count > 0
    }

    func formatModelCost(_ cost: Double) -> String {
        Formatters.formatCost(cost, style: currencyDisplayStyle)
    }

    var lastRefreshDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "Never"
        }
        let absolute = Formatters.formatAbsoluteTime(snapshot.refreshedAt)
        let relative = Formatters.formatRelativeRefresh(snapshot.refreshedAt)
        return "\(absolute) (\(relative))"
    }

    /// Latest Langfuse observation activity (separate from local refresh time).
    /// Distinguishes never-fetched ("—"), a successful empty window ("No recent
    /// activity"), and servers with no core-only activity endpoint.
    var lastActivityDisplay: String {
        if snapshot.activityUnavailable {
            return "Unavailable on this server"
        }
        if let activity = snapshot.lastActivityAt {
            let absolute = Formatters.formatAbsoluteTime(activity)
            let relative = Formatters.formatRelativeRefresh(activity)
            return "\(absolute) (\(relative))"
        }
        if snapshot.lastActivityRefreshedAt != nil {
            return "No recent activity"
        }
        return "—"
    }

    /// Section freshness for the footer: label + last success per section.
    var sectionFreshness: [(label: String, date: Date?)] {
        let context = currentContext()
        let schedules = scheduleStore.schedules(for: context)
        func date(for section: MetricsQuerySection, fallback: Date?) -> Date? {
            schedules[section]?.lastSuccess ?? fallback
        }
        return [
            ("Totals", snapshot.refreshedAt == .distantPast ? nil : snapshot.refreshedAt),
            ("Health", date(for: .levels, fallback: snapshot.metrics.levelsRefreshedAt)),
            ("Models", date(for: .models, fallback: snapshot.metrics.modelsRefreshedAt)),
            ("Chart", date(for: .sparkline, fallback: snapshot.metrics.sparklineRefreshedAt)),
            ("Activity", snapshot.activityUnavailable ? nil : snapshot.lastActivityRefreshedAt)
        ]
    }
}
