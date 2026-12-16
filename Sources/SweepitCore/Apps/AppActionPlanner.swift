import Foundation

/// The two destructive actions the Apps view offers.
public enum AppAction: String, Sendable, Hashable {
    case clearCache
    case uninstall
}

/// Why an app action can't run right now.
public enum AppActionBlock: Equatable, Sendable {
    case running(appName: String)
    case notRemovable(reason: String)
    case nothingToClear

    public var message: String {
        switch self {
        case let .running(appName):
            "\(appName) is running. Quit it first, then try again."
        case let .notRemovable(reason):
            reason
        case .nothingToClear:
            "This app has no cache to clear."
        }
    }
}

/// Turns an `InstalledApp` into `ScanItem`s for the existing `ReclaimEngine`, plus the narrow
/// `PathValidator` that allows exactly those paths. Never deletes anything itself.
public enum AppActionPlanner {
    /// Running-app check shared with `ReclaimEngine` (exact bundle ID or helper sub-bundle).
    public static func runningBundleID(
        for app: InstalledApp,
        runningBundleIDs: Set<String>,
        detector: RunningAppDetector = RunningAppDetector()
    ) -> String? {
        detector.runningBundleID(forAppBundleID: app.bundleID, runningBundleIDs: runningBundleIDs)
    }

    public static func block(
        for action: AppAction,
        app: InstalledApp,
        runningBundleIDs: Set<String>,
        detector: RunningAppDetector = RunningAppDetector()
    ) -> AppActionBlock? {
        if runningBundleID(for: app, runningBundleIDs: runningBundleIDs, detector: detector) != nil {
            return .running(appName: app.displayName)
        }
        switch action {
        case .clearCache:
            return cacheTargets(for: app).isEmpty ? .nothingToClear : nil
        case .uninstall:
            if let reason = app.removability.reason {
                return .notRemovable(reason: reason)
            }
            return nil
        }
    }

    /// `~/Library/Caches/<bundle id>…` folders and the container's `Data/Library/Caches`.
    public static func cacheTargets(for app: InstalledApp) -> [AppFolder] {
        app.cacheFolders.filter { $0.bytes > 0 || !app.isSized }
    }

    /// The bundle first, then every matched leftover, largest first.
    public static func uninstallCandidates(for app: InstalledApp) -> [AppFolder] {
        let leftovers = app.folders
            .filter { folder in
                // A container's caches are removed with the container; don't list them twice.
                folder.location != .containerCaches
                    || !app.folders.contains { $0.location == .container && folder.path.hasPrefix($0.path + "/") }
            }
            .sorted { lhs, rhs in
                lhs.bytes != rhs.bytes ? lhs.bytes > rhs.bytes : lhs.path < rhs.path
            }
        return [app.bundleFolder] + leftovers
    }

    /// Safe-tier item clearing only the app's caches.
    public static func cacheClearItem(for app: InstalledApp) -> ScanItem? {
        let targets = cacheTargets(for: app)
        guard !targets.isEmpty else { return nil }
        return item(
            id: "app-cache::\(app.bundleID)",
            title: "\(app.displayName) cache",
            subtitle: "Rebuilds automatically",
            risk: .safe,
            category: .caches,
            app: app,
            folders: targets
        )
    }

    /// Review-tier item moving the bundle and the picked leftovers to the Trash.
    /// The bundle is always included; `deselectedPaths` only removes leftovers.
    public static func uninstallItem(for app: InstalledApp, deselectedPaths: Set<String> = []) -> ScanItem {
        let folders = uninstallCandidates(for: app).filter { folder in
            folder.location == .bundle || !deselectedPaths.contains(folder.path)
        }
        return item(
            id: "app-uninstall::\(app.bundleID)",
            title: "Uninstall \(app.displayName)",
            subtitle: "Moves to Trash",
            risk: .review,
            category: .system,
            app: app,
            folders: folders
        )
    }

    /// Expected entry types, so a path that changed type since the scan is refused.
    public static func expectedKinds(for item: ScanItem, app: InstalledApp) -> [String: FileEntryKind] {
        let all = [app.bundleFolder] + app.folders
        let wanted = Set(item.targetPaths)
        return Dictionary(
            all.filter { wanted.contains($0.path) }.map { ($0.path, $0.entryKind) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// A validator that allows only `item`'s paths, and only those that are app-owned locations.
    public static func validator(
        for item: ScanItem,
        environment: ProbeEnvironment,
        selfBundlePath: String? = AppMetadataReaders.currentAppBundlePath()
    ) -> PathValidator {
        PathValidator.forAppOwnedTargets(item.targetPaths, environment: environment, selfBundlePath: selfBundlePath)
    }

    private static func item(
        id: String,
        title: String,
        subtitle: String,
        risk: RiskTier,
        category: ScanCategory,
        app: InstalledApp,
        folders: [AppFolder]
    ) -> ScanItem {
        let children = folders.map { folder in
            ScanChildItem(
                id: "\(id)::\(folder.path)",
                title: folder.location.title,
                bundleIdentifierHint: app.bundleID,
                path: folder.path,
                bytes: folder.bytes
            )
        }
        return ScanItem(
            id: id,
            title: title,
            subtitle: subtitle,
            risk: risk,
            category: category,
            bytes: children.reduce(0) { $0 + $1.bytes },
            itemCount: children.count,
            targetPaths: children.map(\.path),
            children: children,
            iconHint: risk == .safe ? .cache : .trash
        )
    }
}
