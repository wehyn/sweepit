import Darwin
import Foundation

/// Apps found by `AppInventoryScanner.discover()`, before sizing.
public struct AppDiscovery: Sendable {
    public let apps: [InstalledApp]
    /// Bundle IDs of apps Sweepit saw but doesn't list (system apps, apps in subfolders, invalid
    /// bundles). Leftover matching never hands their data to a listed app.
    public let otherKnownBundleIDs: Set<String>
}

/// Builds the installed-apps inventory. Read-only: never modifies the filesystem.
///
/// Lists `.app` bundles directly inside /Applications, /Applications/Utilities and ~/Applications that
/// are real directories (not symlinks), have a readable `Info.plist` with a valid bundle ID and an
/// `APPL` package type, and are not on a read-only (sealed system) volume. Sizes use `DirectoryWalker`
/// (allocated blocks, hard links counted once, symlinks never followed).
public struct AppInventoryScanner: Sendable {
    public typealias LastUsedProvider = @Sendable (String) -> Date?
    public typealias SigningInfoProvider = @Sendable (String) -> AppSigningInfo?

    public static let sweepitBundleID = "com.wehyn.sweepit"
    static let maxInfoPlistBytes: Int64 = 4 * 1024 * 1024

    public let environment: ProbeEnvironment
    public let walker: DirectoryWalker
    public let maxConcurrentSizers: Int
    public let selfBundlePath: String?
    private let lastUsedProvider: LastUsedProvider
    private let signingInfoProvider: SigningInfoProvider

    public init(
        environment: ProbeEnvironment = .live(),
        walker: DirectoryWalker = DirectoryWalker(),
        maxConcurrentSizers: Int = 4,
        selfBundlePath: String? = AppMetadataReaders.currentAppBundlePath(),
        lastUsedProvider: @escaping LastUsedProvider = AppMetadataReaders.spotlightLastUsedDate,
        signingInfoProvider: @escaping SigningInfoProvider = AppMetadataReaders.codeSigningInfo
    ) {
        self.environment = environment
        self.walker = walker
        self.maxConcurrentSizers = max(1, maxConcurrentSizers)
        self.selfBundlePath = selfBundlePath.map(PathValidator.normalize)
        self.lastUsedProvider = lastUsedProvider
        self.signingInfoProvider = signingInfoProvider
    }

    // MARK: - Streaming scan

    /// Streams the unsized list first, then progress while apps are sized, ending with a complete
    /// snapshot. Cancelling the consuming task stops the scan.
    public func scanStream() -> AsyncStream<AppInventorySnapshot> {
        AsyncStream { continuation in
            let task = Task {
                if let final = try? await scan(onProgress: { continuation.yield($0) }) {
                    continuation.yield(final)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Discovers, matches leftovers, and sizes every app. Throws `CancellationError` when cancelled.
    @concurrent
    public func scan(
        onProgress: @Sendable (AppInventorySnapshot) -> Void = { _ in }
    ) async throws -> AppInventorySnapshot {
        try Task.checkCancellation()
        var apps = try discoverWithLeftovers()
        onProgress(AppInventorySnapshot(apps: apps, isComplete: false))

        try await withThrowingTaskGroup(of: (Int, InstalledApp).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < apps.count else { return }
                let index = nextIndex
                let app = apps[index]
                nextIndex += 1
                group.addTask { (index, try self.sized(app)) }
            }
            for _ in 0..<maxConcurrentSizers {
                enqueueNext()
            }
            var lastProgress = Date.distantPast
            while let (index, sizedApp) = try await group.next() {
                apps[index] = sizedApp
                enqueueNext()
                let now = Date()
                if now.timeIntervalSince(lastProgress) >= 0.15 {
                    lastProgress = now
                    onProgress(AppInventorySnapshot(apps: apps, isComplete: false, scannedAt: now))
                }
            }
        }

        return AppInventorySnapshot(apps: apps, isComplete: true)
    }

    /// Discovered apps with their matched leftovers attached (sizes still zero).
    public func discoverWithLeftovers() throws -> [InstalledApp] {
        let discovery = try discover()
        let matcher = AppLeftoverMatcher(environment: environment)
        let leftovers = matcher.match(
            apps: discovery.apps,
            otherKnownBundleIDs: discovery.otherKnownBundleIDs,
            entries: matcher.indexLibrary()
        )
        return discovery.apps.map { app in
            var copy = app
            copy.folders = leftovers[app.bundlePath] ?? []
            return copy
        }
    }

    // MARK: - Discovery

    public func discover() throws -> AppDiscovery {
        let parents = AppOwnedLocation.bundleParents(environment)
        var apps: [InstalledApp] = []
        var seenPaths = Set<String>()
        var others = Set<String>()

        for parent in parents {
            try POSIXWalk.forEachEntry(in: parent) { name in
                try Task.checkCancellation()
                guard !name.hasPrefix(".") else { return }
                let path = POSIXWalk.childPath(parent, name)
                if AppOwnedLocation.classify(path, environment: environment) == .bundle {
                    switch readApp(at: path) {
                    case let .listed(app):
                        if seenPaths.insert(app.bundlePath).inserted { apps.append(app) }
                    case let .skipped(bundleID):
                        if let bundleID { others.insert(bundleID) }
                    }
                } else if !parents.contains(path), AppLeftoverMatcher.entryKind(atPath: path) == .directory {
                    // e.g. /Applications/Microsoft Office/: not listed, but its apps' data is protected.
                    others.formUnion(bundleIDs(inFolder: path))
                }
            }
        }

        for relative in ["System/Applications", "System/Applications/Utilities"] {
            others.formUnion(bundleIDs(inFolder: environment.systemPath(relative)))
        }
        return AppDiscovery(apps: apps, otherKnownBundleIDs: others)
    }

    /// Measures the bundle and every leftover. Container data excludes the container's caches,
    /// which are counted separately.
    public func sized(_ app: InstalledApp) throws -> InstalledApp {
        var copy = app
        copy.bundleBytes = try walker.measure(at: app.bundlePath).allocatedBytes
        let cachePaths = app.folders.filter { $0.location == .containerCaches }.map(\.path)
        copy.folders = try app.folders.map { folder in
            var measured = folder
            let excluded = folder.location == .container
                ? Set(cachePaths.filter { $0.hasPrefix(folder.path + "/") })
                : []
            measured.bytes = try walker.measure(at: folder.path, excludedPaths: excluded).allocatedBytes
            return measured
        }
        copy.isSized = true
        return copy
    }

    // MARK: - Bundle reading

    enum ReadResult {
        case listed(InstalledApp)
        case skipped(bundleID: String?)
    }

    func readApp(at rawPath: String) -> ReadResult {
        let path = PathValidator.normalize(rawPath)
        guard case let .success(st) = POSIXWalk.lstatEntry(path), (st.st_mode & S_IFMT) == S_IFDIR else {
            return .skipped(bundleID: nil)
        }
        guard let info = Self.readInfoPlist(bundlePath: path),
              let bundleID = info["CFBundleIdentifier"] as? String,
              AppOwnedLocation.isValidBundleID(bundleID)
        else { return .skipped(bundleID: nil) }

        if let packageType = info["CFBundlePackageType"] as? String, packageType != "APPL" {
            return .skipped(bundleID: bundleID)
        }
        // Apple's own apps live on the sealed, read-only system volume (or behind Cryptex symlinks).
        if AppMetadataReaders.isOnReadOnlyVolume(path) {
            return .skipped(bundleID: bundleID)
        }

        let name = (path as NSString).lastPathComponent
        let displayName = String(name.dropLast(4))
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)
        let isAppStore = AppLeftoverMatcher.entryKind(atPath: path + "/Contents/_MASReceipt/receipt") == .file

        return .listed(InstalledApp(
            bundlePath: path,
            displayName: displayName.isEmpty ? bundleID : displayName,
            bundleID: bundleID,
            version: version?.trimmingCharacters(in: .whitespacesAndNewlines),
            lastUsed: lastUsedProvider(path),
            signing: signingInfoProvider(path) ?? AppSigningInfo(teamID: nil),
            isAppStore: isAppStore,
            removability: removability(path: path, bundleID: bundleID, owner: st.st_uid, isAppStore: isAppStore)
        ))
    }

    /// Sweepit only moves bundles the user can move themselves; it never asks for admin rights.
    func removability(path: String, bundleID: String, owner: uid_t, isAppStore: Bool) -> AppRemovability {
        if path == selfBundlePath || bundleID.caseInsensitiveCompare(Self.sweepitBundleID) == .orderedSame {
            return .notRemovable(reason: "This is Sweepit. Quit it and drag it to the Trash in Finder.")
        }
        let parent = (path as NSString).deletingLastPathComponent
        if access(parent, W_OK) == 0 && access(path, W_OK) == 0 {
            return .removable
        }
        if isAppStore {
            return .notRemovable(reason: "Installed from the App Store and owned by macOS. Sweepit never asks for admin rights; remove it from Launchpad or Finder.")
        }
        if owner == 0 {
            return .notRemovable(reason: "Owned by the system (root). Sweepit never asks for admin rights; remove it in Finder.")
        }
        return .notRemovable(reason: "You don't have permission to move this app. Sweepit never asks for admin rights; remove it in Finder.")
    }

    /// Bundle IDs of `.app` bundles directly inside `folder` (used only to protect their data).
    func bundleIDs(inFolder folder: String) -> Set<String> {
        var ids = Set<String>()
        POSIXWalk.forEachEntry(in: folder) { name in
            guard (name as NSString).pathExtension.lowercased() == "app" else { return }
            let path = POSIXWalk.childPath(folder, name)
            guard AppLeftoverMatcher.entryKind(atPath: path) == .directory,
                  let id = Self.readInfoPlist(bundlePath: path)?["CFBundleIdentifier"] as? String,
                  AppOwnedLocation.isValidBundleID(id)
            else { return }
            ids.insert(id)
        }
        return ids
    }

    /// Reads `Contents/Info.plist` without following symlinks at either level.
    static func readInfoPlist(bundlePath: String) -> [String: Any]? {
        let contents = bundlePath + "/Contents"
        let plistPath = contents + "/Info.plist"
        guard AppLeftoverMatcher.entryKind(atPath: contents) == .directory,
              case let .success(st) = POSIXWalk.lstatEntry(plistPath),
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) <= maxInfoPlistBytes,
              let data = FileManager.default.contents(atPath: plistPath)
        else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
