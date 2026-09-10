import Foundation

/// Per-section schedule store keyed by `QueryContext`. Session-scoped state
/// plus optional versioned persistence so pause deadlines and section cadences
/// survive a restart without ever showing cached values as current.
///
/// The store also tracks the authoritative **shared Metrics-bucket pause** per
/// connection context, persisted independently of any section's cadence: a 429
/// on any metrics request pauses every metrics request for that connection
/// (they draw from the same server-side bucket), and manual/forced refreshes
/// must honor it too.
final class ScheduleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var byContext: [String: [MetricsQuerySection: SectionSchedule]] = [:]
    private var metricsPauseByContext: [String: Date] = [:]
    private let userDefaults: UserDefaults?
    private static let persistedKey = "langfuse.menubar.sectionSchedules.v2"
    private static let persistedPauseKey = "langfuse.menubar.metricsBucketPause.v1"

    /// - Parameter userDefaults: suite for pause/cadence persistence; `nil` keeps
    ///   the store purely in-memory (tests and fixture mode).
    init(userDefaults: UserDefaults? = .standard) {
        self.userDefaults = userDefaults
        loadPersisted()
    }

    private func contextKey(_ context: QueryContext) -> String {
        "\(context.connectionID.uuidString)|\(context.normalizedHost)|\(context.publicKey)"
    }

    func schedules(for context: QueryContext) -> [MetricsQuerySection: SectionSchedule] {
        lock.lock()
        defer { lock.unlock() }
        return byContext[contextKey(context)] ?? [:]
    }

    func schedule(for section: MetricsQuerySection, context: QueryContext) -> SectionSchedule {
        schedules(for: context)[section] ?? SectionSchedule()
    }

    func setSchedule(_ schedule: SectionSchedule, for section: MetricsQuerySection, context: QueryContext) {
        lock.lock()
        byContext[contextKey(context), default: [:]][section] = schedule
        persistLocked()
        lock.unlock()
    }

    /// Authoritative shared Metrics-bucket resume time for this connection, or
    /// nil when the bucket is not paused. Never before `now`.
    func metricsBucketPausedUntil(context: QueryContext, now: Date) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        guard let until = metricsPauseByContext[contextKey(context)] else { return nil }
        return until > now ? until : nil
    }

    /// Record a shared-bucket 429 pause. Only a *later* deadline extends an
    /// existing pause (the earliest outstanding deadline may already cover it,
    /// and the same response can be applied more than once).
    func recordMetricsBucketPause(until: Date, context: QueryContext) {
        lock.lock()
        let key = contextKey(context)
        if let existing = metricsPauseByContext[key] {
            if until > existing {
                metricsPauseByContext[key] = until
                persistLocked()
            }
        } else {
            metricsPauseByContext[key] = until
            persistLocked()
        }
        lock.unlock()
    }

    /// Clear the shared-bucket pause (successful bucket recovery observed).
    func clearMetricsBucketPause(context: QueryContext) {
        lock.lock()
        metricsPauseByContext.removeValue(forKey: contextKey(context))
        persistLocked()
        lock.unlock()
    }

    func apply(
        _ outcome: SectionFetchOutcome,
        context: QueryContext,
        scheduler: SectionScheduler,
        at now: Date
    ) {
        lock.lock()
        let key = contextKey(context)
        let current = byContext[key, default: [:]][outcome.section] ?? SectionSchedule()
        byContext[key, default: [:]][outcome.section] = scheduler.apply(outcome, to: current, at: now)
        // A section 429 pauses the whole shared bucket, not just this section.
        if let until = outcome.rateLimitedUntil, until > now {
            if metricsPauseByContext[key].map({ until > $0 }) ?? true {
                metricsPauseByContext[key] = until
            }
        }
        persistLocked()
        lock.unlock()
    }

    func reset(context: QueryContext) {
        lock.lock()
        let key = contextKey(context)
        byContext.removeValue(forKey: key)
        metricsPauseByContext.removeValue(forKey: key)
        persistLocked()
        lock.unlock()
    }

    /// Remove all persisted schedule state ("Clear local data").
    func clearAll() {
        lock.lock()
        byContext.removeAll()
        metricsPauseByContext.removeAll()
        persistLocked()
        lock.unlock()
    }

    // MARK: - Persistence (versioned, timestamps only — never metric values)

    private struct PersistedState: Codable {
        struct Entry: Codable {
            var contextKey: String
            var section: String
            var lastSuccess: TimeInterval?
            var lastAttempt: TimeInterval?
            var nextEligibleAttempt: TimeInterval
            var consecutiveFailures: Int
        }

        var version: Int
        var entries: [Entry]
    }

    private func persistLocked() {
        guard let userDefaults else { return }
        var entries: [PersistedState.Entry] = []
        for (contextKey, sections) in byContext {
            for (section, schedule) in sections {
                entries.append(
                    PersistedState.Entry(
                        contextKey: contextKey,
                        section: section.rawValue,
                        lastSuccess: schedule.lastSuccess?.timeIntervalSince1970,
                        lastAttempt: schedule.lastAttempt?.timeIntervalSince1970,
                        nextEligibleAttempt: schedule.nextEligibleAttempt.timeIntervalSince1970,
                        consecutiveFailures: schedule.consecutiveFailures
                    )
                )
            }
        }
        let state = PersistedState(version: 2, entries: entries)
        if let data = try? JSONEncoder().encode(state) {
            userDefaults.set(data, forKey: Self.persistedKey)
        }
        let pauses: [String: TimeInterval] = metricsPauseByContext.mapValues(\.timeIntervalSince1970)
        if let data = try? JSONEncoder().encode(pauses) {
            userDefaults.set(data, forKey: Self.persistedPauseKey)
        }
    }

    private func loadPersisted() {
        guard let userDefaults else { return }
        // v2 (current) or v1 (pre-bucket-pause) schedule payloads both load.
        if let data = userDefaults.data(forKey: Self.persistedKey),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data),
           (state.version == 1 || state.version == 2) {
            for entry in state.entries {
                guard let section = MetricsQuerySection(rawValue: entry.section) else { continue }
                let schedule = SectionSchedule(
                    lastSuccess: entry.lastSuccess.map { Date(timeIntervalSince1970: $0) },
                    lastAttempt: entry.lastAttempt.map { Date(timeIntervalSince1970: $0) },
                    nextEligibleAttempt: Date(timeIntervalSince1970: entry.nextEligibleAttempt),
                    consecutiveFailures: entry.consecutiveFailures
                )
                byContext[entry.contextKey, default: [:]][section] = schedule
            }
        }
        if let data = userDefaults.data(forKey: Self.persistedPauseKey),
           let pauses = try? JSONDecoder().decode([String: TimeInterval].self, from: data) {
            metricsPauseByContext = pauses.mapValues { Date(timeIntervalSince1970: $0) }
        }
    }
}
