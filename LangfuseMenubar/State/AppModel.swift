import Foundation
import AppKit

enum ConnectionStatus: Equatable, Sendable {
    case idle
    case loading
    case ok
    case error(String)
    /// Automatic refresh paused until `until` due to HTTP 429.
    case rateLimited(until: Date)

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .loading: return "Refreshing…"
        case .ok: return "Connected"
        case .error(let message): return message
        case .rateLimited:
            return "Rate limited — retrying later"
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
    /// When automatic refreshes may resume after a 429. Nil = not paused.
    @Published private(set) var rateLimitedUntil: Date?
    @Published var hasCompletedOnboarding: Bool
    @Published var menuBarMetric: MenuBarMetric
    @Published var refreshInterval: RefreshInterval
    @Published var testConnectionMessage: String?
    @Published var isTestingConnection: Bool = false

    /// Draft fields for Settings / Onboarding forms.
    @Published var draftDisplayName: String = ""
    @Published var draftHost: String = ""
    @Published var draftPublicKey: String = ""
    @Published var draftSecretKey: String = ""

    private let settings: SettingsStore
    private let keychain: KeychainStoreing
    private let api: LangfuseAPIClienting
    private var refreshTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    /// Bumped on each refresh start and connection save so stale in-flight work cannot apply.
    private var refreshGeneration: UInt64 = 0

    init(
        settings: SettingsStore = SettingsStore(),
        keychain: KeychainStoreing = KeychainStore(),
        api: LangfuseAPIClienting = LangfuseAPIClient()
    ) {
        self.settings = settings
        self.keychain = keychain
        self.api = api

        let config = settings.loadConnection()
        self.connection = config
        self.hasCompletedOnboarding = settings.hasCompletedOnboarding
        self.menuBarMetric = settings.menuBarMetric
        self.refreshInterval = settings.refreshInterval
        syncDraftFromConnection()
        loadSecretIntoDraft()
    }

    // MARK: - Lifecycle

    func onAppear() {
        if hasCompletedOnboarding, hasStoredCredentials {
            // First successful connection path after launch: force breakdown once.
            refresh(forceBreakdown: true)
            startTimer()
        }
    }

    func prepareSettingsForm() {
        syncDraftFromConnection()
        loadSecretIntoDraft()
        testConnectionMessage = nil
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Credentials

    var hasStoredCredentials: Bool {
        connection.hasCredentialsShape && (secretKeyFromKeychain() != nil)
    }

    private func secretKeyFromKeychain() -> String? {
        let account = KeychainAccount.secretKey(connectionId: connection.id)
        do {
            guard let data = try keychain.getSecret(account: account),
                  let string = String(data: data, encoding: .utf8),
                  !string.isEmpty else {
                return nil
            }
            return string
        } catch {
            return nil
        }
    }

    private func loadSecretIntoDraft() {
        draftSecretKey = secretKeyFromKeychain() ?? ""
    }

    private func syncDraftFromConnection() {
        draftDisplayName = connection.displayName
        draftHost = connection.hostString
        draftPublicKey = connection.publicKey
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

        var config = connection
        if name.isEmpty {
            config.displayName = "Langfuse"
        } else {
            config.displayName = name
        }
        config.hostString = host
        config.publicKey = publicKey

        settings.saveConnection(config)
        settings.menuBarMetric = menuBarMetric
        settings.refreshInterval = refreshInterval
        connection = config

        let secretAccount = KeychainAccount.secretKey(connectionId: config.id)
        let publicAccount = KeychainAccount.publicKey(connectionId: config.id)
        try keychain.setSecret(Data(secret.utf8), account: secretAccount)
        try keychain.setSecret(Data(publicKey.utf8), account: publicAccount)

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
    ///   Timer path passes false so breakdown is at most hourly.
    func refresh(forceBreakdown: Bool) {
        // Always cancel previous work and bump generation first so stale results cannot apply,
        // even if this call bails out on missing credentials.
        refreshTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration

        guard let secret = secretKeyFromKeychain(), connection.hasCredentialsShape else {
            status = .error(AppError.missingCredentials.errorDescription ?? "Missing credentials")
            return
        }

        status = .loading
        lastErrorMessage = nil

        let host = connection.hostString
        let publicKey = connection.publicKey
        let hostForSnapshot = host
        let includeBreakdown = RefreshPlanner.shouldFetchBreakdown(
            now: Date(),
            lastBreakdown: snapshot.breakdownRefreshedAt,
            force: forceBreakdown
        )
        let options = MetricsFetchOptions(includeBreakdown: includeBreakdown)

        refreshTask = Task { [weak self] in
            guard let self else { return }
            do {
                let metrics = try await self.api.fetchDailyMetrics(
                    host: host,
                    publicKey: publicKey,
                    secretKey: secret,
                    now: Date(),
                    options: options
                )
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    let now = Date()
                    var next = self.snapshot
                    next.mergeFetchResult(
                        metrics,
                        includeBreakdown: includeBreakdown,
                        hostString: hostForSnapshot,
                        at: now
                    )
                    self.snapshot = next
                    self.isStale = false
                    self.rateLimitedUntil = nil
                    self.status = .ok
                    self.lastErrorMessage = nil
                }
            } catch {
                let mapped = AppError.map(error)
                await MainActor.run {
                    guard generation == self.refreshGeneration else { return }
                    if case .cancelled = mapped {
                        self.finishRefreshCancelled()
                        return
                    }
                    if case .rateLimited(let retryAfter) = mapped {
                        let until = retryAfter ?? Date().addingTimeInterval(RetryAfterParser.defaultPause)
                        self.rateLimitedUntil = until
                        // Keep last successful snapshot; mark stale if we had data.
                        if self.snapshot.refreshedAt != .distantPast {
                            self.isStale = true
                        }
                        self.status = .rateLimited(until: until)
                        self.lastErrorMessage = ConnectionStatus.rateLimited(until: until).label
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

    private func finishRefreshCancelled() {
        if case .loading = status {
            if let until = rateLimitedUntil, Date() < until {
                status = .rateLimited(until: until)
            } else if snapshot.refreshedAt == .distantPast {
                status = .idle
            } else if isStale {
                status = .error(lastErrorMessage ?? "Stale")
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
                    guard let self else { return }
                    // Auto path: pause while rate-limited; totals always when due; breakdown hourly.
                    let now = Date()
                    guard RefreshPlanner.shouldRunAutomaticRefresh(
                        now: now,
                        rateLimitedUntil: self.rateLimitedUntil
                    ) else {
                        return
                    }
                    self.refresh(forceBreakdown: false)
                }
            }
        }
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
        NSApp.terminate(nil)
    }

    // MARK: - Display helpers

    var isRateLimited: Bool {
        if case .rateLimited = status { return true }
        if let until = rateLimitedUntil, Date() < until { return true }
        return false
    }

    var rateLimitCaption: String? {
        guard isRateLimited else { return nil }
        return "Rate limited — retrying later"
    }

    var menuBarTitle: String {
        switch menuBarMetric {
        case .cost:
            if snapshot.refreshedAt == .distantPast {
                return "—"
            }
            return Formatters.formatCost(snapshot.todayCost)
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

    var costDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "—"
        }
        return Formatters.formatCost(snapshot.todayCost)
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

    var hasErrors: Bool {
        guard let count = snapshot.metrics.errorCount else { return false }
        return count > 0
    }

    var lastRefreshDisplay: String {
        if snapshot.refreshedAt == .distantPast {
            return "Never"
        }
        let absolute = Formatters.formatAbsoluteTime(snapshot.refreshedAt)
        let relative = Formatters.formatRelativeRefresh(snapshot.refreshedAt)
        return "\(absolute) (\(relative))"
    }
}
