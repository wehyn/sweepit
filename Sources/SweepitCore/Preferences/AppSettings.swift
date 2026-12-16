import Foundation

/// Persists Sweepit user preferences in `UserDefaults`.
public final class AppSettingsStore: @unchecked Sendable {
    private enum Key {
        static let menuBarMetric = "sweepit.menuBarMetric"
        static let trashReviewItems = "sweepit.trashReviewItems"
        static let dismissedFDABanner = "sweepit.dismissedFDABanner"
        static let lowSpaceAlertEnabled = "sweepit.lowSpaceAlertEnabled"
        static let lowSpaceThresholdGB = "sweepit.lowSpaceThresholdGB"
        static let lowSpaceAlertLatched = "sweepit.lowSpaceAlertLatched"
        static let projectArtifactFolders = "sweepit.projectArtifactFolders"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var menuBarMetric: MenuBarMetric {
        get {
            guard let raw = defaults.string(forKey: Key.menuBarMetric),
                  let metric = MenuBarMetric(rawValue: raw) else {
                return .freeSpace
            }
            return metric
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.menuBarMetric)
        }
    }

    /// Review items move to Trash by default.
    public var trashReviewItems: Bool {
        get {
            if defaults.object(forKey: Key.trashReviewItems) == nil {
                return true
            }
            return defaults.bool(forKey: Key.trashReviewItems)
        }
        set {
            defaults.set(newValue, forKey: Key.trashReviewItems)
        }
    }

    public var dismissedFDABanner: Bool {
        get { defaults.bool(forKey: Key.dismissedFDABanner) }
        set { defaults.set(newValue, forKey: Key.dismissedFDABanner) }
    }

    /// Opt-in low-space notification. Off by default.
    public var lowSpaceAlertEnabled: Bool {
        get { defaults.bool(forKey: Key.lowSpaceAlertEnabled) }
        set { defaults.set(newValue, forKey: Key.lowSpaceAlertEnabled) }
    }

    public var lowSpaceThreshold: LowSpaceThreshold {
        get { LowSpaceThreshold(rawValue: defaults.integer(forKey: Key.lowSpaceThresholdGB)) ?? .gb20 }
        set { defaults.set(newValue.rawValue, forKey: Key.lowSpaceThresholdGB) }
    }

    /// Persisted so a relaunch while still low on space does not notify again.
    public var lowSpaceAlertLatched: Bool {
        get { defaults.bool(forKey: Key.lowSpaceAlertLatched) }
        set { defaults.set(newValue, forKey: Key.lowSpaceAlertLatched) }
    }

    /// Extra project folders scanned for build output, besides the default ones that exist.
    public var projectArtifactFolders: [String] {
        get { defaults.stringArray(forKey: Key.projectArtifactFolders) ?? [] }
        set { defaults.set(newValue, forKey: Key.projectArtifactFolders) }
    }
}
