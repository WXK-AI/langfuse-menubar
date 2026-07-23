import Foundation
#if canImport(ServiceManagement)
import ServiceManagement
#endif

// MARK: - Public status

enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    /// Not the main app bundle, unsupported platform, or unknown SMAppService status.
    case unavailable
}

protocol LaunchAtLoginControlling: Sendable {
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws
}

// MARK: - Pure mapper (testable without SMAppService side effects)

/// Mirror of `SMAppService.Status` so unit tests never touch ServiceManagement.
enum LaunchAtLoginServiceStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
    case unknown
}

enum LaunchAtLoginStatusMapper {
    static func map(_ status: LaunchAtLoginServiceStatus) -> LaunchAtLoginStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        case .unknown:
            return .unavailable
        }
    }

    #if os(macOS) && canImport(ServiceManagement)
    static func map(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        map(mirror(status))
    }

    static func mirror(_ status: SMAppService.Status) -> LaunchAtLoginServiceStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .notRegistered
        case .notFound:
            return .notFound
        @unknown default:
            return .unknown
        }
    }
    #endif
}

// MARK: - Live SMAppService wrapper

struct SMAppServiceLaunchAtLoginController: LaunchAtLoginControlling {
    var status: LaunchAtLoginStatus {
        #if os(macOS) && canImport(ServiceManagement)
        LaunchAtLoginStatusMapper.map(SMAppService.mainApp.status)
        #else
        .unavailable
        #endif
    }

    func setEnabled(_ enabled: Bool) throws {
        #if os(macOS) && canImport(ServiceManagement)
        let current = status
        if enabled {
            if current == .enabled { return }
            do {
                try SMAppService.mainApp.register()
            } catch {
                throw AppError.launchAtLogin(error.localizedDescription)
            }
        } else {
            // Already off — avoid unregister() throwing when not registered.
            if current == .disabled || current == .unavailable { return }
            do {
                try SMAppService.mainApp.unregister()
            } catch {
                throw AppError.launchAtLogin(error.localizedDescription)
            }
        }
        #else
        throw AppError.launchAtLogin("Launch at login is only available on macOS.")
        #endif
    }
}
