import Foundation
import AppKit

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
    /// Session-scoped active threshold alerts (edge-triggered; not persisted).
    private var activeThresholdAlerts: Set<ThresholdAlert> = []
    /// Extra delay after local midnight before forcing a day-boundary refresh.
    private static let midnightRefreshDelay: TimeInterval = 1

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
        syncDraftFromConnection()
        syncWarningDraftsFromSettings()
        loadSecretIntoDraft()
        reconcileLaunchAtLoginOnLaunch()
        if startsAutomatically {
            onAppear()
        }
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

    /// Refresh after system wake when credentials exist and metrics auto-refresh is not paused.
    func handleSystemWake() {
        guard hasStoredCredentials else { return }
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

    /// Day-boundary handler: force breakdown when credentials exist and metrics auto-refresh is allowed.
    func performMidnightRefreshIfDue() {
        guard hasStoredCredentials else { return }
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

    /// Test seam for the midnight handler.
    func handleMidnightForTesting() {
        performMidnightRefreshIfDue()
    }

    func prepareSettingsForm() {
        syncDraftFromConnection()
        syncWarningDraftsFromSettings()
        draftSecretKey = cachedSecretKey ?? ""
        testConnectionMessage = nil
        launchAtLoginMessage = nil
        refreshLaunchAtLoginFromSystem()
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
                return
            }
            cachedSecretKey = string
            draftSecretKey = string
        } catch {
            cachedSecretKey = nil
            draftSecretKey = ""
        }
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

        // Keychain first: if the write fails, UserDefaults / in-memory connection stay unchanged.
        // The public key is an identifier, not a secret, and is already persisted with the connection.
        let secretAccount = KeychainAccount.secretKey(connectionId: config.id)
        try keychain.setSecret(Data(secret.utf8), account: secretAccount)

        settings.saveConnection(config)
        settings.menuBarMetric = menuBarMetric
        settings.refreshInterval = refreshInterval
        settings.currencyDisplayStyle = currencyDisplayStyle
        settings.dailyCostWarning = costWarning
        settings.p95LatencyWarningMs = p95Warning
        settings.errorRateWarning = errorFraction
        connection = config
        cachedSecretKey = secret
        dailyCostWarning = costWarning
        p95LatencyWarningMs = p95Warning
        errorRateWarning = errorFraction

        settings.hasCompletedOnboarding = true
        hasCompletedOnboarding = true
        testConnectionMessage = "Saved."
        restartTimer()
        // Credentials save: force breakdown on first successful connection after save.
        invalidateAndRefresh(forceBreakdown: true)
    }

    // MARK: - Test connection

    func testConnection() {
        guard !isTestingConnection else { return }
        isTestingConnection = true
        testConnectionMessage = "Testing…"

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
                    self.testConnectionMessage = "Connection successful."
                    self.isTestingConnection = false
                }
            } catch {
                let mapped = AppError.map(error)
                await MainActor.run {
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

    /// - Parameter forceBreakdown: When true (manual / save / launch), always include breakdown.
    ///   Timer path passes false so breakdown is at most every 4 hours.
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
        let hostForSnapshot = host
        let includeBreakdown = RefreshPlanner.shouldFetchBreakdown(
            now: clock.now(),
            lastBreakdown: snapshot.breakdownRefreshedAt,
            force: forceBreakdown
        )
        let options = MetricsFetchOptions(includeBreakdown: includeBreakdown)

        refreshTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fetchNow = await MainActor.run { self.clock.now() }
                let metrics = try await self.api.fetchDailyMetrics(
                    host: host,
                    publicKey: publicKey,
                    secretKey: secret,
                    now: fetchNow,
                    options: options
                )
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    let now = self.clock.now()
                    var next = self.snapshot
                    next.mergeFetchResult(
                        metrics,
                        includeBreakdown: includeBreakdown,
                        hostString: hostForSnapshot,
                        at: now
                    )
                    self.snapshot = next
                    self.isStale = false
                    self.metricsRateLimitedUntil = nil
                    self.status = .ok
                    self.lastErrorMessage = nil
                    // Edge-triggered local notifications for threshold breaches (session-scoped).
                    self.processThresholdNotifications(generation: generation)
                }

                // Best-effort companion: latest activity on the same totals cadence.
                // Failure must not invalidate metrics already applied above.
                await self.applyLatestActivityBestEffort(
                    host: host,
                    publicKey: publicKey,
                    secretKey: secret,
                    generation: generation
                )
            } catch {
                let mapped = AppError.map(error)
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    if case .cancelled = mapped {
                        self.finishRefreshCancelled()
                        return
                    }
                    if case .rateLimited(let retryAfter) = mapped {
                        let until = retryAfter ?? self.clock.now().addingTimeInterval(RetryAfterParser.defaultPause)
                        self.metricsRateLimitedUntil = until
                        // Keep last successful snapshot; mark stale if we had data.
                        if self.snapshot.refreshedAt != .distantPast {
                            self.isStale = true
                        }
                        self.status = .rateLimited(until: until)
                        self.lastErrorMessage = ConnectionStatus.rateLimited(until: until).label
                        return
                    }
                    if mapped.isOfflineLike {
                        if self.snapshot.refreshedAt != .distantPast {
                            self.isStale = true
                        }
                        self.status = .offline
                        self.lastErrorMessage = ConnectionStatus.offline.label
                        return
                    }
                    // Keep last successful snapshot; mark stale.
                    if self.snapshot.refreshedAt != .distantPast {
                        self.isStale = true
                    }
                    self.status = .error(mapped.errorDescription ?? "Refresh failed")
                    self.lastErrorMessage = mapped.errorDescription
                }
            }
        }
    }

    /// Fetch latest observation activity; never clears metrics. On 429, pause activity path only.
    private func applyLatestActivityBestEffort(
        host: String,
        publicKey: String,
        secretKey: String,
        generation: UInt64
    ) async {
        // Skip activity while the observations bucket is paused.
        let skip: Bool = await MainActor.run {
            !RefreshPlanner.shouldRunAutomaticRefresh(
                now: self.clock.now(),
                rateLimitedUntil: self.observationsRateLimitedUntil
            )
        }
        if skip { return }

        do {
            let activityAt = try await api.fetchLatestActivity(
                host: host,
                publicKey: publicKey,
                secretKey: secretKey
            )
            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
                var next = self.snapshot
                // Successful fetch: stamp refresh time even when the window is empty (nil activity).
                next.lastActivityAt = activityAt
                next.lastActivityRefreshedAt = self.clock.now()
                self.snapshot = next
                self.observationsRateLimitedUntil = nil
            }
        } catch {
            let mapped = AppError.map(error)
            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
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

    func startTimer() {
        timerTask?.cancel()
        let interval = refreshInterval.timeInterval
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    self?.performAutomaticTimerTick()
                }
            }
        }
    }

    /// One automatic timer iteration: pause while metrics-rate-limited; otherwise totals (breakdown per planner).
    func performAutomaticTimerTick() {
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
            // Authorization prompt when user turns notifications on (or re-enables).
            Task { [weak self] in
                guard let self else { return }
                _ = await self.notifier.requestAuthorizationIfNeeded()
                // Evaluate current snapshot so an already-breached metric notifies once.
                await MainActor.run {
                    self.processThresholdNotifications(generation: self.refreshGeneration)
                }
            }
        } else {
            // Reset session edge state so re-enabling can fire again for current breaches.
            let toClear = Array(activeThresholdAlerts)
            activeThresholdAlerts = []
            if !toClear.isEmpty {
                Task { [weak self] in
                    await self?.notifier.clearAlerts(toClear)
                }
            }
        }
    }

    // MARK: - Threshold notifications (edge-triggered)

    /// Diff current warnings vs session-active set; fire / clear via injected notifier.
    /// In-app badges always use `thresholdWarnings` independently of this path.
    private func processThresholdNotifications(generation: UInt64) {
        guard thresholdNotificationsEnabled else { return }

        let warnings = thresholdWarnings
        let result = ThresholdAlertEvaluator.transitions(
            previous: activeThresholdAlerts,
            warnings: warnings
        )
        activeThresholdAlerts = result.active

        guard !result.fire.isEmpty || !result.clear.isEmpty else { return }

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

        Task { [weak self] in
            guard let self else { return }
            // Drop superseded work after a newer refresh / invalidate.
            let stillCurrent = await MainActor.run { generation == self.refreshGeneration }
            guard stillCurrent else { return }

            if !firePayloads.isEmpty {
                let granted = await self.notifier.requestAuthorizationIfNeeded()
                guard granted else {
                    // Denied: silent no-op for posts; in-app badges remain via thresholdWarnings.
                    // Still clear recovered notifications if any.
                    if !clearList.isEmpty {
                        await self.notifier.clearAlerts(clearList)
                    }
                    return
                }
                for (alert, title, body) in firePayloads {
                    await self.notifier.postAlert(alert, title: title, body: body)
                }
            }
            if !clearList.isEmpty {
                await self.notifier.clearAlerts(clearList)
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
    /// Distinguishes never-fetched ("—") from a successful empty window ("No recent activity").
    var lastActivityDisplay: String {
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
}
