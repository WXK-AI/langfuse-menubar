import Foundation

/// Typed connection-test state bound to the exact draft revision that was
/// tested. Editing any connection field invalidates a stale result — a success
/// for host A can never stay green while the form points at host B.
enum ConnectionTestState: Equatable, Sendable {
    case idle
    case testing(revision: UInt64)
    case success(revision: UInt64)
    case failure(revision: UInt64, message: String)

    var isTesting: Bool {
        if case .testing = self { return true }
        return false
    }
}
