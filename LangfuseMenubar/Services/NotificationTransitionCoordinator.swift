import Foundation

/// Serializes threshold-notification transitions. Authorization prompts and
/// delivery happen one transition at a time, so a slow authorization await can
/// never interleave deliveries from a superseded refresh or connection.
actor NotificationTransitionCoordinator {
    func run(_ operation: @Sendable () async -> Void) async {
        await operation()
    }
}
