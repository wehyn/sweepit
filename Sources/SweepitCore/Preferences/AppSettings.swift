import Foundation

/// Persists Sweepit user preferences in `UserDefaults`.
public final class AppSettingsStore: @unchecked Sendable {
    private enum Key {
        static let menuBarMetric = "sweepit.menuBarMetric"
        static let trashReviewItems = "sweepit.trashReviewItems"
        static let dismissedFDABanner = "sweepit.dismissedFDABanner"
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
}
