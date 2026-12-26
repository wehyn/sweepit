import Darwin
import Foundation

/// Safety rules shared by `AppSupportCachesProbe`, `AppSupportServiceWorkersProbe`,
/// and `PathValidator` for caches inside `~/Library/Application Support`.
///
/// Only exact allowlisted cache folder names at least 2 levels below
/// `~/Library/Application Support` (depth 1...6 below `<TopLevelApp>`) are ever matched
/// or permitted for removal. Neighbouring user data (`Local Storage`, `IndexedDB`,
/// `Cookies`, `Session Storage`, `databases`, `Preferences`, `vm_bundles`, etc.),
/// Apple/system folders, symlinks, hidden folders, and `<TopLevelApp>` itself are
/// always refused.
public enum AppSupportCacheRules {
    public enum Tier: Sendable, Equatable, Hashable {
        case safe
        case review
    }

    public struct MatchedDirectory: Equatable, Hashable, Sendable {
        public let appFolderName: String
        public let path: String
        public let relativePathBelowApp: String
        public let tier: Tier

        public init(
            appFolderName: String,
            path: String,
            relativePathBelowApp: String,
            tier: Tier
        ) {
            self.appFolderName = appFolderName
            self.path = path
            self.relativePathBelowApp = relativePathBelowApp
            self.tier = tier
        }
    }

    /// Exact leaf directory names safe to clear (regenerated automatically on next app launch).
    public static let safeCacheDirectoryNames: Set<String> = [
        "Cache",
        "Code Cache",
        "GPUCache",
        "GrShaderCache",
        "DawnCache",
        "DawnGraphiteCache",
        "DawnWebGPUCache",
        "GraphiteDawnCache",
        "ShaderCache",
        "CachedData",
        "Cache.noindex",
        "component_crx_cache"
    ]

    /// Names other software also uses, e.g. for game data. They count only with Chromium's layout.
    private static let ambiguousCacheNames: Set<String> = ["Cache", "Cache.noindex", "CachedData", "ShaderCache"]

    /// `true` unless `path` has an ambiguous name and nothing marks it as a Chromium/Electron cache:
    /// Chromium's own files inside it, or a sibling cache folder only Chromium creates.
    static func hasExpectedCacheLayout(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard ambiguousCacheNames.contains(name) else { return true }
        let parent = (path as NSString).deletingLastPathComponent
        let markers = ["Cache_Data", "data_0"].map { POSIXWalk.childPath(path, $0) }
            + ["Code Cache", "GPUCache"].map { POSIXWalk.childPath(parent, $0) }
        return markers.contains {
            if case .success = POSIXWalk.lstatEntry($0) { true } else { false }
        }
    }

    /// Exact leaf directory names requiring review before removal (moves to Trash by default).
    public static let reviewCacheDirectoryNames: Set<String> = [
        "Service Worker"
    ]

    /// Top-level folders inside `~/Library/Application Support` owned by Apple/macOS or holding
    /// sensitive system databases. Never scanned or cleared by these probes.
    public static let excludedTopLevelFolders: Set<String> = [
        "Apple",
        "AddressBook",
        "CallHistoryDB",
        "CallHistoryTransactions",
        "CloudDocs",
        "CoreData",
        "Dock",
        "FileProvider",
        "Knowledge",
        "MobileSync",
        "SyncServices",
        "CrashReporter",
        "iCloud"
    ]

    private static let excludedTopLevelFoldersLowercased: Set<String> = Set(
        excludedTopLevelFolders.map { $0.lowercased() }
    )

    /// Relative paths below `~/Library/Application Support` already claimed by dedicated probes.
    public static let dedicatedProbeExcludedRelativePaths: Set<String> = [
        "discord/Cache"
    ]

    /// Maximum directory depth walked below `~/Library/Application Support/<TopLevelApp>`.
    public static let maxSearchDepth = 6

    /// `true` when `folderName` is an excluded Apple/system/sensitive top-level folder.
    public static func isExcludedTopLevelFolder(_ folderName: String) -> Bool {
        guard !folderName.isEmpty, !folderName.hasPrefix(".") else { return true }
        let lower = folderName.lowercased()
        if lower.hasPrefix("com.apple.") {
            return true
        }
        return excludedTopLevelFoldersLowercased.contains(lower)
    }

    /// `true` when `normalizedPath` is already owned by a dedicated built-in probe (e.g. `discord-cache`).
    public static func isDedicatedProbePath(_ normalizedPath: String, environment: ProbeEnvironment) -> Bool {
        let appSupport = PathValidator.normalize(environment.homePath("Library/Application Support"))
        let path = normalizedPath.lowercased()
        for relative in dedicatedProbeExcludedRelativePaths {
            // `Discord/Cache` is the same folder on a case-insensitive volume.
            let excluded = PathValidator.normalize(POSIXWalk.childPath(appSupport, relative)).lowercased()
            if path == excluded || path.hasPrefix(excluded + "/") {
                return true
            }
        }
        return false
    }

    /// Re-validates a candidate Safe cache folder inside `~/Library/Application Support`
    /// before `PathValidator` may add an exact scope for it.
    public static func isRemovableSafeCache(_ path: String, environment: ProbeEnvironment) -> Bool {
        isRemovable(path, tier: .safe, environment: environment)
    }

    /// Re-validates a candidate Review `Service Worker` folder inside `~/Library/Application Support`
    /// before `PathValidator` may add an exact scope for it.
    public static func isRemovableServiceWorker(_ path: String, environment: ProbeEnvironment) -> Bool {
        isRemovable(path, tier: .review, environment: environment)
    }

    /// `findMatchedDirectories(in:)` limited to `tier`.
    public static func findMatchedDirectories(
        in environment: ProbeEnvironment,
        tier: Tier
    ) throws -> [MatchedDirectory] {
        try findMatchedDirectories(in: environment).filter { $0.tier == tier }
    }

    /// Walks `~/Library/Application Support` once, looking for matched directories of both tiers.
    /// Never follows symlinks, never crosses volumes, never enters hidden or excluded folders,
    /// and prunes descent whenever a Safe cache or `Service Worker` folder is encountered.
    public static func findMatchedDirectories(
        in environment: ProbeEnvironment,
        walker: DirectoryWalker = DirectoryWalker()
    ) throws -> [MatchedDirectory] {
        let home = PathValidator.normalize(environment.homeDirectory)
        let appSupport = PathValidator.normalize(environment.homePath("Library/Application Support"))

        guard let appSupportDevice = verifyRealDirectoryChain(appSupport, below: home) else {
            return []
        }

        var matches: [MatchedDirectory] = []
        var visitedDirs = 0

        try POSIXWalk.forEachEntry(in: appSupport) { appName in
            try Task.checkCancellation()
            guard !isExcludedTopLevelFolder(appName) else { return }

            let appDir = POSIXWalk.childPath(appSupport, appName)
            guard case let .success(appStat) = POSIXWalk.lstatEntry(appDir),
                  (appStat.st_mode & S_IFMT) == S_IFDIR,
                  appStat.st_dev == appSupportDevice
            else { return }

            var stack: [(dir: String, relativeParts: [String])] = [(appDir, [])]
            while let (dir, relativeParts) = stack.popLast() {
                visitedDirs += 1
                if visitedDirs.isMultiple(of: 64) {
                    try Task.checkCancellation()
                }

                let failure = POSIXWalk.forEachEntry(in: dir, directoriesOnly: true) { name in
                    guard !name.hasPrefix(".") else { return }
                    let childPath = POSIXWalk.childPath(dir, name)
                    guard case let .success(st) = POSIXWalk.lstatEntry(childPath),
                          (st.st_mode & S_IFMT) == S_IFDIR,
                          st.st_dev == appSupportDevice
                    else { return }

                    let nextParts = relativeParts + [name]
                    if safeCacheDirectoryNames.contains(name) {
                        if !isDedicatedProbePath(childPath, environment: environment)
                            && hasExpectedCacheLayout(childPath) {
                            matches.append(
                                MatchedDirectory(
                                    appFolderName: appName,
                                    path: childPath,
                                    relativePathBelowApp: nextParts.joined(separator: "/"),
                                    tier: .safe
                                )
                            )
                        }
                        // Prune descent so nested cache directories are never double-counted.
                        return
                    }

                    if reviewCacheDirectoryNames.contains(name) {
                        matches.append(
                            MatchedDirectory(
                                appFolderName: appName,
                                path: childPath,
                                relativePathBelowApp: nextParts.joined(separator: "/"),
                                tier: .review
                            )
                        )
                        // Prune descent (prevents double-counting Service Worker/CacheStorage, etc.).
                        return
                    }

                    if nextParts.count < maxSearchDepth {
                        stack.append((childPath, nextParts))
                    }
                }
                walker.report(failure)
            }
        }

        return matches.sorted { $0.path < $1.path }
    }

    /// Formats a relative path below `<TopLevelApp>` cleanly so deep partition IDs remain
    /// readable in a narrow 444 px panel while preserving the leaf cache directory name.
    public static func conciseRelativeTitle(_ relativePath: String) -> String {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return relativePath }

        let shortened = parts.enumerated().map { index, segment -> String in
            let isLeaf = (index == parts.count - 1)
            guard !isLeaf, segment.count > 22 else { return segment }
            let prefix = segment.prefix(15)
            return "\(prefix)…"
        }
        return shortened.joined(separator: "/")
    }

    // MARK: - Validation Internals

    private static func isRemovable(
        _ path: String,
        tier: Tier,
        environment: ProbeEnvironment
    ) -> Bool {
        guard !path.isEmpty,
              path.hasPrefix("/"),
              !path.contains("\0"),
              !path.contains("\n"),
              !path.contains("\r")
        else { return false }

        let rawSegments = path.split(separator: "/", omittingEmptySubsequences: true)
        if rawSegments.contains("..") || rawSegments.contains(".") {
            return false
        }

        let normalized = PathValidator.normalize(path)
        guard normalized == path else { return false }

        let home = PathValidator.normalize(environment.homeDirectory)
        let appSupport = PathValidator.normalize(environment.homePath("Library/Application Support"))
        guard normalized.hasPrefix(appSupport + "/") else { return false }

        let components = normalized
            .dropFirst(appSupport.count + 1)
            .split(separator: "/")
            .map(String.init)

        // Must be strictly at least 2 levels below ~/Library/Application Support:
        // components[0] = <TopLevelApp>, components[1...] = relative path below app (depth 1...6).
        guard components.count >= 2 else { return false }
        let depthBelowApp = components.count - 1
        guard depthBelowApp >= 1, depthBelowApp <= maxSearchDepth else { return false }

        let topLevelApp = components[0]
        guard !isExcludedTopLevelFolder(topLevelApp) else { return false }

        // Refuse any hidden/dot/traversal segments anywhere below Application Support.
        guard !components.contains(where: { $0.hasPrefix(".") || $0 == ".." }) else {
            return false
        }

        // Refuse nested caches inside an already matched cache or Service Worker folder.
        let intermediate = components.dropFirst().dropLast()
        for segment in intermediate {
            if safeCacheDirectoryNames.contains(segment) || reviewCacheDirectoryNames.contains(segment) {
                return false
            }
        }

        guard let leaf = components.last else { return false }
        switch tier {
        case .safe:
            guard safeCacheDirectoryNames.contains(leaf), hasExpectedCacheLayout(normalized) else { return false }
            guard !isDedicatedProbePath(normalized, environment: environment) else { return false }
        case .review:
            guard reviewCacheDirectoryNames.contains(leaf) else { return false }
        }

        // Verify every component from home down to leaf is a real directory (no symlinks)
        // and everything below ~/Library/Application Support stays on the same volume.
        guard let appSupportDevice = verifyRealDirectoryChain(appSupport, below: home),
              let leafDevice = verifyRealDirectoryChain(normalized, below: appSupport, expectedDevice: appSupportDevice),
              leafDevice == appSupportDevice
        else { return false }

        return true
    }

    /// Verifies that every component from `anchor` down to `path` exists, is a real directory
    /// (never a symlink), and optionally resides on `expectedDevice`. Returns `st_dev` of `path`.
    static func verifyRealDirectoryChain(
        _ path: String,
        below anchor: String,
        expectedDevice: dev_t? = nil
    ) -> dev_t? {
        guard path.hasPrefix(anchor + "/") else { return nil }

        guard case let .success(anchorStat) = POSIXWalk.lstatEntry(anchor),
              (anchorStat.st_mode & S_IFMT) == S_IFDIR
        else { return nil }

        var current = anchor
        var lastDevice = anchorStat.st_dev
        for component in path.dropFirst(anchor.count + 1).split(separator: "/") {
            current = POSIXWalk.childPath(current, String(component))
            guard case let .success(st) = POSIXWalk.lstatEntry(current),
                  (st.st_mode & S_IFMT) == S_IFDIR
            else { return nil }
            if let expectedDevice, st.st_dev != expectedDevice {
                return nil
            }
            lastDevice = st.st_dev
        }

        if let expectedDevice, lastDevice != expectedDevice {
            return nil
        }
        return lastDevice
    }
}
