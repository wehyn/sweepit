import Foundation

/// One app-owned path (the bundle or a leftover) with its measured size.
public struct AppFolder: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let location: AppLocationKind
    public let entryKind: FileEntryKind
    public var bytes: Int64

    public init(path: String, location: AppLocationKind, entryKind: FileEntryKind, bytes: Int64 = 0) {
        self.path = path
        self.location = location
        self.entryKind = entryKind
        self.bytes = max(0, bytes)
    }

    public var storageKind: AppStorageKind { location.storageKind }
}

/// Whether Sweepit may move an app bundle to the Trash without asking for admin rights.
public enum AppRemovability: Hashable, Sendable {
    case removable
    case notRemovable(reason: String)

    public var isRemovable: Bool { self == .removable }

    public var reason: String? {
        if case let .notRemovable(reason) = self { return reason }
        return nil
    }
}

/// Code signature details used to match team-ID group containers.
public struct AppSigningInfo: Hashable, Sendable {
    public let teamID: String?
    public let applicationGroups: [String]

    public init(teamID: String?, applicationGroups: [String] = []) {
        self.teamID = teamID
        self.applicationGroups = applicationGroups
    }
}

/// A user-installed app bundle with its App / Data / Caches breakdown.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { bundlePath }
    public let bundlePath: String
    public let displayName: String
    public let bundleID: String
    public let version: String?
    public let lastUsed: Date?
    public let signing: AppSigningInfo
    public let isAppStore: Bool
    public let removability: AppRemovability
    public var bundleBytes: Int64
    /// Leftovers owned by this app (never includes the bundle itself).
    public var folders: [AppFolder]
    public var isSized: Bool

    public init(
        bundlePath: String,
        displayName: String,
        bundleID: String,
        version: String? = nil,
        lastUsed: Date? = nil,
        signing: AppSigningInfo = AppSigningInfo(teamID: nil),
        isAppStore: Bool = false,
        removability: AppRemovability = .removable,
        bundleBytes: Int64 = 0,
        folders: [AppFolder] = [],
        isSized: Bool = false
    ) {
        self.bundlePath = bundlePath
        self.displayName = displayName
        self.bundleID = bundleID
        self.version = version
        self.lastUsed = lastUsed
        self.signing = signing
        self.isAppStore = isAppStore
        self.removability = removability
        self.bundleBytes = max(0, bundleBytes)
        self.folders = folders
        self.isSized = isSized
    }

    public var bundleFolder: AppFolder {
        AppFolder(path: bundlePath, location: .bundle, entryKind: .directory, bytes: bundleBytes)
    }

    public var dataFolders: [AppFolder] { folders.filter { $0.storageKind == .data } }
    public var cacheFolders: [AppFolder] { folders.filter { $0.storageKind == .caches } }

    public var dataBytes: Int64 { dataFolders.reduce(0) { $0 + $1.bytes } }
    public var cacheBytes: Int64 { cacheFolders.reduce(0) { $0 + $1.bytes } }
    public var totalBytes: Int64 { bundleBytes + dataBytes + cacheBytes }

    public func bytes(for kind: AppStorageKind) -> Int64 {
        switch kind {
        case .app: bundleBytes
        case .data: dataBytes
        case .caches: cacheBytes
        }
    }
}

/// Classifies apps as unused when Spotlight says they were last opened over six months ago.
public enum AppUsage {
    public static let unusedMonths = 6

    /// Unknown last-used dates are never treated as unused.
    public static func isUnused(lastUsed: Date?, now: Date) -> Bool {
        guard let lastUsed,
              let cutoff = Calendar(identifier: .gregorian).date(byAdding: .month, value: -unusedMonths, to: now)
        else { return false }
        return lastUsed < cutoff
    }
}

/// Progressive or complete result of an inventory scan.
public struct AppInventorySnapshot: Equatable, Sendable {
    public let apps: [InstalledApp]
    public let sizedCount: Int
    public let isComplete: Bool
    public let scannedAt: Date

    public init(apps: [InstalledApp], isComplete: Bool, scannedAt: Date = Date()) {
        self.apps = AppInventorySnapshot.sorted(apps)
        self.sizedCount = apps.count { $0.isSized }
        self.isComplete = isComplete
        self.scannedAt = scannedAt
    }

    public var totalCount: Int { apps.count }

    public func unusedApps(now: Date) -> [InstalledApp] {
        apps.filter { AppUsage.isUnused(lastUsed: $0.lastUsed, now: now) }
    }

    public func inUseApps(now: Date) -> [InstalledApp] {
        apps.filter { !AppUsage.isUnused(lastUsed: $0.lastUsed, now: now) }
    }

    /// Returns a copy with paths that a reclaim run removed taken out of the inventory.
    /// A trashed bundle removes the app; a cleared container keeps the folder but drops its freed bytes.
    public func applying(_ summary: ReclaimRunSummary) -> AppInventorySnapshot {
        var removed: [String: Int64] = [:]
        for outcome in summary.outcomes where outcome.disposition == .trashed || outcome.disposition == .deleted {
            removed[PathValidator.normalize(outcome.path), default: 0] += outcome.bytesFreed
        }
        guard !removed.isEmpty else { return self }
        // Something is left at these paths, so they stay listed with what remains.
        let partlyRemoved = Set(summary.outcomes.filter { $0.disposition == .failed }.map { PathValidator.normalize($0.path) })

        let updated = apps.compactMap { app -> InstalledApp? in
            let bundlePath = PathValidator.normalize(app.bundlePath)
            if removed[bundlePath] != nil, !partlyRemoved.contains(bundlePath) { return nil }
            var copy = app
            copy.folders = app.folders.compactMap { folder in
                let path = PathValidator.normalize(folder.path)
                guard let freed = removed[path] else { return folder }
                guard folder.location == .containerCaches || partlyRemoved.contains(path) else { return nil }
                var cleared = folder
                cleared.bytes = max(0, folder.bytes - freed)
                return cleared
            }
            return copy
        }
        return AppInventorySnapshot(apps: updated, isComplete: isComplete, scannedAt: scannedAt)
    }

    /// Sized apps by total size (largest first), then apps still being sized by name.
    static func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.sorted { lhs, rhs in
            if lhs.isSized != rhs.isSized { return lhs.isSized }
            if lhs.isSized, lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            let byName = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if byName != .orderedSame { return byName == .orderedAscending }
            return lhs.bundlePath < rhs.bundlePath
        }
    }
}
