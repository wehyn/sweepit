import Foundation

/// Built-in Milestone 2 probes grounded in verified macOS storage locations.
public enum BuiltInProbes {
    /// - Parameter projectFolders: extra user-chosen folders for `ProjectArtifactsProbe`, read at scan time.
    public static func all(projectFolders: @escaping @Sendable () -> [String] = { [] }) -> [any StorageProbe] {
        [
            DirectoryProbe(
                id: "xcode-derived-data",
                title: "Xcode DerivedData",
                baseNote: "Rebuilds on next build",
                relativePath: "Library/Developer/Xcode/DerivedData",
                risk: .safe,
                category: .developer,
                iconHint: .xcode
            ),
            DirectoryProbe(
                id: "homebrew-cache",
                title: "Homebrew downloads",
                baseNote: "Old bottles & installers",
                relativePath: "Library/Caches/Homebrew",
                risk: .safe,
                category: .developer,
                iconHint: .terminal
            ),
            DirectoryProbe(
                id: "npm-cache",
                title: "npm cache",
                baseNote: "Re-downloads on install",
                relativePath: ".npm/_cacache",
                risk: .safe,
                category: .developer,
                iconHint: .terminal
            ),
            DirectoryProbe(
                id: "pnpm-store",
                title: "pnpm store",
                baseNote: "In-use packages free no space",
                relativePath: "Library/pnpm/store",
                risk: .review,
                category: .developer,
                iconHint: .terminal
            ),
            DirectoryProbe(
                id: "chrome-cache",
                title: "Chrome cache",
                baseNote: "Rebuilds as you browse",
                relativePath: "Library/Caches/Google/Chrome",
                risk: .safe,
                category: .caches,
                iconHint: .chrome
            ),
            DirectoryProbe(
                id: "spotify-cache",
                title: "Spotify cache",
                baseNote: "Streaming audio cache",
                relativePath: "Library/Caches/com.spotify.client",
                risk: .safe,
                category: .caches,
                iconHint: .spotify
            ),
            DirectoryProbe(
                id: "discord-cache",
                title: "Discord cache",
                baseNote: "Rebuilds on launch",
                relativePath: "Library/Application Support/discord/Cache",
                risk: .safe,
                category: .caches,
                iconHint: .discord
            ),
            OtherUserCachesProbe(),
            AppSupportCachesProbe(),
            AppSupportServiceWorkersProbe(),
            HomeDotCacheProbe(),
            TrashProbe(),
            OldUserLogsProbe(),
            SimulatorRuntimesProbe(),
            DownloadsInstallersProbe(),
            IOSBackupsProbe(),
            ProjectArtifactsProbe(userFolders: projectFolders),
            LargeManagedDataProbe(),
            LocalSnapshotsProbe()
        ] + KnownCleanupKind.allCases.map(KnownCleanupProbe.init(kind:))
    }
}

/// Generic probe for a single user-home directory whose entire contents share one risk tier.
public struct DirectoryProbe: StorageProbe {
    public let id: String
    public let title: String
    public let baseNote: String
    public let relativePath: String
    public let risk: RiskTier
    public let category: ScanCategory
    public let iconHint: ScanIconHint

    public init(
        id: String,
        title: String,
        baseNote: String,
        relativePath: String,
        risk: RiskTier,
        category: ScanCategory,
        iconHint: ScanIconHint
    ) {
        self.id = id
        self.title = title
        self.baseNote = baseNote
        self.relativePath = relativePath
        self.risk = risk
        self.category = category
        self.iconHint = iconHint
    }

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath(relativePath)
        // What deleting frees: files also hard-linked from elsewhere (pnpm packages in projects) don't count.
        let summary = try walker.measure(at: path)
        guard summary.reclaimableBytes >= environment.minimumReportedBytes else {
            return []
        }

        let subtitle: String
        if let age = IdleAgeFormatter.suffix(lastModified: summary.mostRecentModificationDate, now: environment.now) {
            subtitle = "\(baseNote) · \(age)"
        } else {
            subtitle = baseNote
        }

        return [
            ScanItem(
                id: id,
                title: title,
                subtitle: subtitle,
                risk: risk,
                category: category,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                targetPaths: [path],
                iconHint: iconHint,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Measures top-level entries inside `~/Library/Caches` as inspectable child rows: caches of known apps and tools
/// (Safe), large tool downloads (Review) and unrecognized folders (Review). Leaves out paths claimed by dedicated
/// probes and caches of macOS itself.
public struct OtherUserCachesProbe: StorageProbe {
    public static let itemID = "other-user-caches"
    public static let downloadsItemID = "user-cache-downloads"
    public static let unrecognizedItemID = "user-cache-unrecognized"

    public let id = OtherUserCachesProbe.itemID

    public static let excludedRelativeSubpaths: [String] = [
        "Library/Caches/Homebrew",
        "Library/Caches/Google/Chrome",
        "Library/Caches/com.spotify.client",
        "Library/Caches/CloudKit",
        "Library/Caches/com.apple.bird",
        "Library/Caches/com.apple.Safari",
        "Library/Caches/com.apple.nsurlsessiond"
    ]

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let root = environment.homePath("Library/Caches")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else {
            walker.reportIfUnreadable(root)
            return []
        }

        let resolver = await environment.appResolver()
        let systemApps = UserCacheRules.systemAppBundleIDs(environment: environment)
        let exclusions = Set(Self.excludedRelativeSubpaths.map { environment.homePath($0).lowercased() })
        var found: [String: (children: [ScanChildItem], permissionErrors: Int)] = [:]

        // Shared vendor folders are listed one level down so one app's row never covers another's.
        let candidates = entries.filter { !$0.hasPrefix(".") }.flatMap { entry -> [String] in
            guard UserCacheRules.sharedVendorFolders.contains(entry) else { return [entry] }
            let vendor = (root as NSString).appendingPathComponent(entry)
            walker.reportIfUnreadable(vendor)
            let nested = (try? fm.contentsOfDirectory(atPath: vendor)) ?? []
            return nested.filter { !$0.hasPrefix(".") }.map { "\(entry)/\($0)" }
        }

        for relative in candidates {
            try Task.checkCancellation()
            let entry = (relative as NSString).lastPathComponent
            let childPath = ((root as NSString).appendingPathComponent(relative) as NSString).standardizingPath
            if exclusions.contains(childPath.lowercased())
                || UserCacheRules.isRefused(childPath, environment: environment)
                || UserCacheRules.belongsToSystem(entry, isInstalledApp: {
                    systemApps.contains($0) || resolver.isInstalled(bundleID: $0)
                }) {
                continue
            }

            let itemID = if HomeCacheRules.isLargeDownload(relative) {
                Self.downloadsItemID
            } else if UserCacheRules.isRecognized(relative, resolver: resolver) {
                Self.itemID
            } else {
                Self.unrecognizedItemID
            }
            let summary = try walker.measure(at: childPath)
            found[itemID, default: ([], 0)].permissionErrors += summary.permissionErrorCount
            guard summary.reclaimableBytes >= environment.minimumReportedBytes else {
                continue
            }

            let child = ScanChildItem(
                id: "\(itemID)::\(childPath)",
                title: Self.friendlyName(for: entry),
                bundleIdentifierHint: UserCacheRules.bundleID(forRelativePath: relative)
                    ?? resolver.resolve(folderName: entry).bundleID,
                path: childPath,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                lastModified: summary.mostRecentModificationDate
            )
            found[itemID, default: ([], 0)].children.append(child)
        }

        func item(
            _ id: String, _ title: String, _ noun: String, _ risk: RiskTier, _ category: ScanCategory, _ icon: ScanIconHint
        ) -> ScanItem? {
            guard let group = found[id], !group.children.isEmpty else { return nil }
            let count = group.children.count
            return Self.item(
                id: id, title: title, label: count == 1 ? "1 \(noun)" : "\(count) \(noun)s", risk: risk,
                category: category, iconHint: icon, children: group.children, permissionErrors: group.permissionErrors
            )
        }
        return [
            item(Self.itemID, "Other user caches", "app cache", .safe, .caches, .cache),
            item(Self.downloadsItemID, "Tool downloads & models", "folder", .review, .developer, .folder),
            // Any program can keep a folder here, and some keep more than a cache, such as uploads still waiting.
            item(Self.unrecognizedItemID, "Unrecognized caches", "folder", .review, .caches, .folder)
        ].compactMap { $0 }
    }

    private static func item(
        id: String,
        title: String,
        label: String,
        risk: RiskTier,
        category: ScanCategory,
        iconHint: ScanIconHint,
        children: [ScanChildItem],
        permissionErrors: Int
    ) -> ScanItem {
        let sorted = children.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return ScanItem(
            id: id,
            title: title,
            subtitle: "\(label) in ~/Library/Caches",
            risk: risk,
            category: category,
            bytes: sorted.reduce(0) { $0 + $1.bytes },
            itemCount: sorted.reduce(0) { $0 + $1.itemCount },
            targetPaths: sorted.map(\.path),
            children: sorted,
            iconHint: iconHint,
            lastModified: sorted.compactMap(\.lastModified).max(),
            permissionErrorCount: permissionErrors
        )
    }

    static func looksLikeBundleIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".")
        guard parts.count >= 3 else { return false }
        let prefixes: Set<Substring> = ["com", "org", "io", "net", "app", "dev", "me", "co", "ai", "sh"]
        return prefixes.contains(parts[0].lowercased()[...])
    }

    static func friendlyName(for folderName: String) -> String {
        guard looksLikeBundleIdentifier(folderName) else {
            return folderName
        }
        let parts = folderName.split(separator: ".").map(String.init)
        let tail = parts.dropFirst(2).joined(separator: " ")
        if !tail.isEmpty {
            return tail
        }
        return parts.last ?? folderName
    }
}

/// Measures `~/.Trash`. Review, not Safe: nothing in it comes back once it is emptied.
public struct TrashProbe: StorageProbe {
    public let id = ScanItem.trashItemID

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath(".Trash")
        let summary = try walker.measure(at: path)
        guard summary.reclaimableBytes >= environment.minimumReportedBytes else {
            return []
        }

        let topLevelCount = (try? FileManager.default.contentsOfDirectory(atPath: path).count) ?? summary.itemCount
        let countLabel = topLevelCount == 1 ? "1 item" : "\(topLevelCount) items"

        return [
            ScanItem(
                id: id,
                title: "Trash",
                subtitle: "\(countLabel) · deleted for good",
                risk: .review,
                category: .trash,
                bytes: summary.reclaimableBytes,
                itemCount: topLevelCount,
                targetPaths: [path],
                iconHint: .trash,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Measures user log files in `~/Library/Logs` older than 7 days.
public struct OldUserLogsProbe: StorageProbe {
    public let id = "user-logs"
    public let maxAgeDays: Int

    public init(maxAgeDays: Int = 7) {
        self.maxAgeDays = maxAgeDays
    }

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath("Library/Logs")
        let cutoff = environment.now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
        let summary = try walker.measure(at: path, olderThan: cutoff, collectMatchedPaths: true)
        guard summary.reclaimableBytes >= environment.minimumReportedBytes else {
            return []
        }

        return [
            ScanItem(
                id: id,
                title: "User logs",
                subtitle: "Older than \(maxAgeDays) days · \(summary.itemCount) files",
                risk: .safe,
                category: .logs,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                targetPaths: summary.matchedPaths.isEmpty ? [path] : summary.matchedPaths,
                iconHint: .console,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Measures Xcode Simulator data as two Review items, because they are removed differently: devices in the user's
/// home move to the Trash, system-wide runtime images are deleted for good and need an administrator.
public struct SimulatorRuntimesProbe: StorageProbe {
    /// The ID both had as one item. Devices keep it, and with it their history.
    public static let devicesItemID = "simulator-runtimes"
    public static let imagesItemID = "simulator-runtime-images"

    /// Lowercased names in the images folder that are not images: CoreSimulator's registry, its staging area
    /// and its mount points.
    private static let nonImageNames: Set<String> = ["images.plist", "inbox", "mnt"]

    public let id = SimulatorRuntimesProbe.devicesItemID

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        try devices(walker: walker, environment: environment) + images(walker: walker, environment: environment)
    }

    private func devices(walker: DirectoryWalker, environment: ProbeEnvironment) throws -> [ScanItem] {
        let path = environment.homePath("Library/Developer/CoreSimulator/Devices")
        let summary = try walker.measure(at: path)
        guard summary.reclaimableBytes >= environment.minimumReportedBytes else { return [] }
        return [
            ScanItem(
                id: Self.devicesItemID,
                title: "Simulator devices",
                subtitle: Self.subtitle("Apps and data in simulators", summary.mostRecentModificationDate, environment),
                risk: .review,
                category: .developer,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                targetPaths: [path],
                iconHint: .xcode,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }

    private func images(walker: DirectoryWalker, environment: ProbeEnvironment) throws -> [ScanItem] {
        let root = environment.systemPath("Library/Developer/CoreSimulator/Images")
        var children: [ScanChildItem] = []
        var permissionErrors = 0
        let failure = try POSIXWalk.forEachEntry(in: root) { name in
            guard !name.hasPrefix("."), !Self.nonImageNames.contains(name.lowercased()) else { return }
            let path = POSIXWalk.childPath(root, name)
            let summary = try walker.measure(at: path)
            permissionErrors += summary.permissionErrorCount
            // A mounted volume inside means the runtime is in use.
            guard summary.reclaimableBytes > 0, !summary.containsOtherVolume else { return }
            children.append(ScanChildItem(
                id: "\(Self.imagesItemID)::\(path)",
                title: name,
                path: path,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                lastModified: summary.mostRecentModificationDate
            ))
        }
        walker.report(failure)
        children.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path }

        let total = children.reduce(Int64(0)) { $0 + $1.bytes }
        guard total >= environment.minimumReportedBytes else { return [] }
        let newest = children.compactMap(\.lastModified).max()
        return [
            ScanItem(
                id: Self.imagesItemID,
                title: "Simulator runtimes",
                subtitle: Self.subtitle("Deleted for good, re-downloads", newest, environment),
                risk: .review,
                category: .developer,
                bytes: total,
                itemCount: children.reduce(0) { $0 + $1.itemCount },
                targetPaths: children.map(\.path),
                children: children,
                iconHint: .xcode,
                requiresAdmin: true,
                lastModified: newest,
                permissionErrorCount: permissionErrors
            )
        ]
    }

    private static func subtitle(_ note: String, _ lastModified: Date?, _ environment: ProbeEnvironment) -> String {
        IdleAgeFormatter.suffix(lastModified: lastModified, now: environment.now).map { "\(note) · \($0)" } ?? note
    }
}

/// Finds disk images and installer packages (`.dmg`, `.pkg`, `.mpkg`) sitting directly in `~/Downloads`.
public struct DownloadsInstallersProbe: StorageProbe {
    public let id = "downloads-installers"

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath("Downloads")
        let summary = try walker.measure(
            at: path,
            maxDepth: 1,
            allowedExtensions: ["dmg", "pkg", "mpkg"],
            collectMatchedPaths: true
        )
        var children: [ScanChildItem] = []
        for filePath in summary.matchedPaths {
            let fileSummary = try walker.measure(at: filePath)
            guard fileSummary.reclaimableBytes > 0 else { continue }
            let name = (filePath as NSString).lastPathComponent
            children.append(
                ScanChildItem(
                    id: "\(id)::\(filePath)",
                    title: name,
                    path: filePath,
                    bytes: fileSummary.reclaimableBytes,
                    itemCount: 1,
                    lastModified: fileSummary.mostRecentModificationDate
                )
            )
        }
        children.sort { $0.bytes > $1.bytes }
        let total = children.reduce(Int64(0)) { $0 + $1.bytes }
        guard total >= environment.minimumReportedBytes else { return [] }

        let countLabel = children.count == 1 ? "1 installer" : "\(children.count) installers"
        return [
            ScanItem(
                id: id,
                title: "Installer files",
                subtitle: "\(countLabel) (.dmg / .pkg) in Downloads",
                risk: .review,
                category: .downloads,
                bytes: total,
                itemCount: children.count,
                targetPaths: children.map(\.path),
                children: children,
                iconHint: .installer,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Finds local iPhone/iPad device backups in `~/Library/Application Support/MobileSync/Backup`.
public struct IOSBackupsProbe: StorageProbe {
    public let id = "ios-backups"

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath("Library/Application Support/MobileSync/Backup")
        let summary = try walker.measure(at: path)
        guard summary.reclaimableBytes >= environment.minimumReportedBytes else {
            return []
        }

        let backupCount = (try? FileManager.default.contentsOfDirectory(atPath: path).filter { !$0.hasPrefix(".") }.count) ?? 1
        let countLabel = backupCount == 1 ? "1 device backup" : "\(backupCount) device backups"
        let ageSuffix = IdleAgeFormatter.suffix(lastModified: summary.mostRecentModificationDate, now: environment.now)
        let subtitle = ageSuffix.map { "\(countLabel) · \($0)" } ?? countLabel

        return [
            ScanItem(
                id: id,
                title: "iOS device backups",
                subtitle: subtitle,
                risk: .review,
                category: .system,
                bytes: summary.reclaimableBytes,
                itemCount: backupCount,
                targetPaths: [path],
                iconHint: .backup,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Detects APFS local Time Machine snapshots (read-only informational row managed by macOS).
public struct LocalSnapshotsProbe: StorageProbe {
    public let id = "local-snapshots"

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let snapshots = environment.localSnapshotLister()
        guard !snapshots.isEmpty else {
            return []
        }

        let countLabel = snapshots.count == 1 ? "1 snapshot" : "\(snapshots.count) snapshots"
        return [
            ScanItem(
                id: id,
                title: "Local snapshots",
                subtitle: "\(countLabel) · macOS thins automatically when space is low",
                risk: .manual,
                category: .system,
                bytes: 0,
                itemCount: snapshots.count,
                targetPaths: ["/"],
                iconHint: .timeMachine
            )
        ]
    }
}
