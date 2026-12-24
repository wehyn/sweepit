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
                baseNote: "Hard-link deduplicated package store",
                relativePath: "Library/pnpm/store",
                risk: .safe,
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
        let summary = try walker.measure(at: path)
        guard summary.allocatedBytes >= environment.minimumReportedBytes else {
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
                bytes: summary.allocatedBytes,
                itemCount: summary.itemCount,
                targetPaths: [path],
                iconHint: iconHint,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Measures top-level entries inside `~/Library/Caches` as inspectable child rows while
/// excluding paths already claimed by dedicated probes and Apple sync caches.
public struct OtherUserCachesProbe: StorageProbe {
    public let id = "other-user-caches"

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
            return []
        }

        let exclusions = Set(Self.excludedRelativeSubpaths.map { environment.homePath($0) })
        var children: [ScanChildItem] = []
        var totalBytes: Int64 = 0
        var totalFileCount = 0
        var newestDate: Date?
        var permissionErrors = 0

        // Shared vendor folders are listed one level down so one app's row never covers another's.
        let candidates = entries.filter { !$0.hasPrefix(".") }.flatMap { entry -> [String] in
            guard UserCacheRules.sharedVendorFolders.contains(entry) else { return [entry] }
            let nested = (try? fm.contentsOfDirectory(atPath: (root as NSString).appendingPathComponent(entry))) ?? []
            return nested.filter { !$0.hasPrefix(".") }.map { "\(entry)/\($0)" }
        }

        for relative in candidates {
            try Task.checkCancellation()
            let entry = (relative as NSString).lastPathComponent
            let childPath = ((root as NSString).appendingPathComponent(relative) as NSString).standardizingPath
            if exclusions.contains(childPath) || UserCacheRules.isRefused(childPath, environment: environment) {
                continue
            }

            let summary = try walker.measure(at: childPath, excludedPaths: exclusions)
            permissionErrors += summary.permissionErrorCount
            guard summary.allocatedBytes >= environment.minimumReportedBytes else {
                continue
            }

            totalBytes += summary.allocatedBytes
            totalFileCount += summary.itemCount
            if let mod = summary.mostRecentModificationDate {
                newestDate = newestDate.map { max($0, mod) } ?? mod
            }

            let bundleHint = UserCacheRules.bundleID(forRelativePath: relative)
                ?? (Self.looksLikeBundleIdentifier(entry) ? entry : nil)
            children.append(
                ScanChildItem(
                    id: "\(id)::\(childPath)",
                    title: Self.friendlyName(for: entry),
                    bundleIdentifierHint: bundleHint,
                    path: childPath,
                    bytes: summary.allocatedBytes,
                    itemCount: summary.itemCount,
                    lastModified: summary.mostRecentModificationDate
                )
            )
        }

        children.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        guard totalBytes >= environment.minimumReportedBytes, !children.isEmpty else {
            return []
        }

        let folderLabel = children.count == 1 ? "1 app cache" : "\(children.count) app caches"
        return [
            ScanItem(
                id: id,
                title: "Other user caches",
                subtitle: "\(folderLabel) in ~/Library/Caches · click to inspect",
                risk: .safe,
                category: .caches,
                bytes: totalBytes,
                itemCount: totalFileCount,
                targetPaths: children.map(\.path),
                children: children,
                iconHint: .cache,
                lastModified: newestDate,
                permissionErrorCount: permissionErrors
            )
        ]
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

/// Measures `~/.Trash`.
public struct TrashProbe: StorageProbe {
    public let id = "user-trash"

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let path = environment.homePath(".Trash")
        let summary = try walker.measure(at: path)
        guard summary.allocatedBytes >= environment.minimumReportedBytes else {
            return []
        }

        let topLevelCount = (try? FileManager.default.contentsOfDirectory(atPath: path).count) ?? summary.itemCount
        let countLabel = topLevelCount == 1 ? "1 item" : "\(topLevelCount) items"

        return [
            ScanItem(
                id: id,
                title: "Trash",
                subtitle: "\(countLabel) waiting in ~/.Trash",
                risk: .safe,
                category: .trash,
                bytes: summary.allocatedBytes,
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
        guard summary.allocatedBytes >= environment.minimumReportedBytes else {
            return []
        }

        return [
            ScanItem(
                id: id,
                title: "User logs",
                subtitle: "Older than \(maxAgeDays) days · \(summary.itemCount) files",
                risk: .safe,
                category: .logs,
                bytes: summary.allocatedBytes,
                itemCount: summary.itemCount,
                targetPaths: summary.matchedPaths.isEmpty ? [path] : summary.matchedPaths,
                iconHint: .console,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount
            )
        ]
    }
}

/// Measures Xcode Simulator runtime images and device data (Review tier — large re-download).
public struct SimulatorRuntimesProbe: StorageProbe {
    public let id = "simulator-runtimes"

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let systemImages = environment.systemPath("Library/Developer/CoreSimulator/Images")
        let userDevices = environment.homePath("Library/Developer/CoreSimulator/Devices")

        let imgSummary = try walker.measure(at: systemImages)
        let devSummary = try walker.measure(at: userDevices)

        let totalBytes = imgSummary.allocatedBytes + devSummary.allocatedBytes
        guard totalBytes >= environment.minimumReportedBytes else {
            return []
        }

        var paths: [String] = []
        if imgSummary.allocatedBytes > 0 { paths.append(systemImages) }
        if devSummary.allocatedBytes > 0 { paths.append(userDevices) }

        let newest = [imgSummary.mostRecentModificationDate, devSummary.mostRecentModificationDate]
            .compactMap { $0 }
            .max()
        let ageSuffix = IdleAgeFormatter.suffix(lastModified: newest, now: environment.now)
        let subtitle = ageSuffix.map { "iOS / watchOS runtimes & devices · \($0)" } ?? "iOS / watchOS runtimes & devices"

        return [
            ScanItem(
                id: id,
                title: "Simulator runtimes",
                subtitle: subtitle,
                risk: .review,
                category: .developer,
                bytes: totalBytes,
                itemCount: imgSummary.itemCount + devSummary.itemCount,
                targetPaths: paths,
                iconHint: .xcode,
                requiresAdmin: imgSummary.allocatedBytes > 0,
                lastModified: newest,
                permissionErrorCount: imgSummary.permissionErrorCount + devSummary.permissionErrorCount
            )
        ]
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
        guard summary.allocatedBytes >= environment.minimumReportedBytes else {
            return []
        }

        var children: [ScanChildItem] = []
        for filePath in summary.matchedPaths {
            let fileSummary = try walker.measure(at: filePath)
            guard fileSummary.allocatedBytes > 0 else { continue }
            let name = (filePath as NSString).lastPathComponent
            children.append(
                ScanChildItem(
                    id: "\(id)::\(filePath)",
                    title: name,
                    path: filePath,
                    bytes: fileSummary.allocatedBytes,
                    itemCount: 1,
                    lastModified: fileSummary.mostRecentModificationDate
                )
            )
        }
        children.sort { $0.bytes > $1.bytes }

        let countLabel = summary.itemCount == 1 ? "1 installer" : "\(summary.itemCount) installers"
        return [
            ScanItem(
                id: id,
                title: "Installer files",
                subtitle: "\(countLabel) (.dmg / .pkg) in Downloads · click to inspect",
                risk: .review,
                category: .downloads,
                bytes: summary.allocatedBytes,
                itemCount: summary.itemCount,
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
        guard summary.allocatedBytes >= environment.minimumReportedBytes else {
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
                bytes: summary.allocatedBytes,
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
