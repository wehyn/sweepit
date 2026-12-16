import Foundation
import ServiceManagement

public enum LaunchAtLoginState: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable
}

public protocol LaunchAtLoginControlling: Sendable {
    func currentState() -> LaunchAtLoginState
    func setEnabled(_ enabled: Bool) throws
}

/// Manages Launch at Login using macOS `SMAppService.mainApp`.
public struct SystemLaunchAtLoginController: LaunchAtLoginControlling {
    public init() {}

    public func currentState() -> LaunchAtLoginState {
        // Unbundled CLI executions (e.g. `swift run`) cannot register as a login item.
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return .unavailable
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return
        }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
