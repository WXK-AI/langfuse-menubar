import Foundation

/// Injectable wall-clock for refresh scheduling, rate-limit resume checks, and snapshot stamps.
/// Named `AppClock` to avoid clashing with Swift Concurrency's `Clock` protocol.
protocol AppClock: Sendable {
    func now() -> Date
}

/// Production clock backed by the system wall time.
struct SystemClock: AppClock {
    func now() -> Date { Date() }
}
