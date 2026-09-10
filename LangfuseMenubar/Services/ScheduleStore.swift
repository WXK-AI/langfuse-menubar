import Foundation

/// Per-section schedule store keyed by `QueryContext`. Session-scoped state
/// plus optional versioned persistence so pause deadlines and section cadences
/// survive a restart without ever showing cached values as current.
final class ScheduleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var byContext: [String: [MetricsQuerySection: SectionSchedule]] = [:]
    private let userDefaults: UserDefaults?
    private static let persistedKey = "langfuse.menubar.sectionSchedules.v1"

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
        persistLocked()
        lock.unlock()
    }

    func reset(context: QueryContext) {
        lock.lock()
        byContext.removeValue(forKey: contextKey(context))
        persistLocked()
        lock.unlock()
    }

    /// Remove all persisted schedule state ("Clear local data").
    func clearAll() {
        lock.lock()
        byContext.removeAll()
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
        let state = PersistedState(version: 1, entries: entries)
        if let data = try? JSONEncoder().encode(state) {
            userDefaults.set(data, forKey: Self.persistedKey)
        }
    }

    private func loadPersisted() {
        guard let userDefaults,
              let data = userDefaults.data(forKey: Self.persistedKey),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data),
              state.version == 1 else { return }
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
}
