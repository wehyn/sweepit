import Darwin
import Foundation

/// Scans `~/Library/Application Support` for allowlisted Safe cache directories
/// (such as Electron/Chromium `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, etc.)
/// and emits one expandable Safe `ScanItem` per application.
public struct AppSupportCachesProbe: StorageProbe {
    public static let probeID = "app-support-caches"
    public static let itemIDPrefix = "app-support-cache::"

    public let id = AppSupportCachesProbe.probeID

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        walker.reportIfUnreadable(environment.homePath("Library/Application Support"))
        let matched = try await environment.appSupportDirectories(tier: .safe, walker: walker)
        guard !matched.isEmpty else { return [] }

        let resolver = await environment.appResolver()
        let grouped = Dictionary(grouping: matched, by: \.appFolderName)
        var items: [ScanItem] = []

        for (appFolderName, directories) in grouped {
            try Task.checkCancellation()
            let identity = resolver.resolve(folderName: appFolderName)
            let itemID = "\(Self.itemIDPrefix)\(appFolderName)"

            var children: [ScanChildItem] = []
            var totalBytes: Int64 = 0
            var totalItemCount = 0
            var newestDate: Date?
            var permissionErrors = 0

            for dir in directories {
                try Task.checkCancellation()
                let summary = try walker.measure(at: dir.path)
                permissionErrors += summary.permissionErrorCount
                guard summary.reclaimableBytes > 0 else { continue }

                totalBytes += summary.reclaimableBytes
                totalItemCount += summary.itemCount
                if let mod = summary.mostRecentModificationDate {
                    newestDate = newestDate.map { max($0, mod) } ?? mod
                }

                children.append(
                    ScanChildItem(
                        id: "\(itemID)::\(dir.path)",
                        title: AppSupportCacheRules.conciseRelativeTitle(dir.relativePathBelowApp),
                        bundleIdentifierHint: identity.bundleID,
                        path: dir.path,
                        bytes: summary.reclaimableBytes,
                        itemCount: summary.itemCount,
                        lastModified: summary.mostRecentModificationDate
                    )
                )
            }

            guard totalBytes >= environment.minimumReportedBytes, !children.isEmpty else {
                continue
            }

            children.sort { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.path < rhs.path
            }

            let subtitle: String
            if children.count == 1 {
                subtitle = "\(children[0].title) in Application Support"
            } else {
                subtitle = "\(children.count) cache folders in Application Support"
            }

            items.append(
                ScanItem(
                    id: itemID,
                    title: "\(identity.displayName) cache",
                    subtitle: subtitle,
                    risk: .safe,
                    category: .caches,
                    bytes: totalBytes,
                    itemCount: totalItemCount,
                    targetPaths: children.map(\.path),
                    children: children,
                    iconHint: .cache,
                    lastModified: newestDate,
                    permissionErrorCount: permissionErrors,
                    bundleIdentifierHint: identity.bundleID
                )
            )
        }

        return items.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }
}

/// Scans `~/Library/Application Support` for `Service Worker` directories (offline web app caches)
/// and reports them as one expandable Review `ScanItem` that moves to Trash by default.
public struct AppSupportServiceWorkersProbe: StorageProbe {
    public static let itemID = "app-support-service-workers"

    public let id = AppSupportServiceWorkersProbe.itemID

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        walker.reportIfUnreadable(environment.homePath("Library/Application Support"))
        let matched = try await environment.appSupportDirectories(tier: .review, walker: walker)
        guard !matched.isEmpty else { return [] }

        let resolver = await environment.appResolver()
        var children: [ScanChildItem] = []
        var matchedApps = Set<String>()
        var totalBytes: Int64 = 0
        var totalItemCount = 0
        var newestDate: Date?
        var permissionErrors = 0

        for dir in matched {
            try Task.checkCancellation()
            let summary = try walker.measure(at: dir.path)
            permissionErrors += summary.permissionErrorCount
            guard summary.reclaimableBytes >= environment.minimumReportedBytes else { continue }

            let identity = resolver.resolve(folderName: dir.appFolderName)
            matchedApps.insert(dir.appFolderName)
            totalBytes += summary.reclaimableBytes
            totalItemCount += summary.itemCount
            if let mod = summary.mostRecentModificationDate {
                newestDate = newestDate.map { max($0, mod) } ?? mod
            }

            let relativeContext = AppSupportCacheRules.conciseRelativeTitle(dir.relativePathBelowApp)
            let childTitle = "\(identity.displayName) · \(relativeContext)"

            children.append(
                ScanChildItem(
                    id: "\(id)::\(dir.path)",
                    title: childTitle,
                    bundleIdentifierHint: identity.bundleID,
                    path: dir.path,
                    bytes: summary.reclaimableBytes,
                    itemCount: summary.itemCount,
                    lastModified: summary.mostRecentModificationDate
                )
            )
        }

        guard totalBytes >= environment.minimumReportedBytes, !children.isEmpty else {
            return []
        }

        children.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.path < rhs.path
        }

        let appCount = matchedApps.count
        let appLabel = appCount == 1 ? "1 app" : "\(appCount) apps"
        return [
            ScanItem(
                id: id,
                title: "App offline caches (Service Worker)",
                subtitle: "\(appLabel) in Application Support",
                risk: .review,
                category: .caches,
                bytes: totalBytes,
                itemCount: totalItemCount,
                targetPaths: children.map(\.path),
                children: children,
                iconHint: .cache,
                lastModified: newestDate,
                permissionErrorCount: permissionErrors
            )
        ]
    }
}

/// Informational Manual-tier rows for large app-owned data that Sweepit never offers to remove.
public struct LargeManagedDataProbe: StorageProbe {
    public static let itemID = "claude-vm-bundles"
    public static let defaultMinimumBytes: Int64 = 100_000_000

    private struct Entry {
        let id: String
        let relativePath: String
        let title: String
        let note: String
        var bundleID: String?
    }

    private static let entries: [Entry] = [
        Entry(
            id: itemID,
            relativePath: "Library/Application Support/Claude/vm_bundles",
            title: "Claude VM images",
            note: "Managed by Claude app",
            bundleID: "com.anthropic.claudefordesktop"
        ),
        Entry(
            id: "claude-code-history",
            relativePath: ".claude/projects",
            title: "Claude Code chat history",
            note: "Your past sessions"
        ),
        Entry(
            id: "prismlauncher-data",
            relativePath: "Library/Application Support/PrismLauncher",
            title: "PrismLauncher game files",
            note: "Includes your worlds"
        ),
        Entry(
            id: "tinycast-images",
            relativePath: "Library/Application Support/com.abueammar.tinycast/images",
            title: "Tinycast images",
            note: "Managed by Tinycast",
            bundleID: "com.abueammar.tinycast"
        )
    ]

    public let id = LargeManagedDataProbe.itemID
    public let minimumBytes: Int64

    public init(minimumBytes: Int64 = LargeManagedDataProbe.defaultMinimumBytes) {
        self.minimumBytes = max(1, minimumBytes)
    }

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let home = PathValidator.normalize(environment.homeDirectory)
        let threshold = environment.minimumReportedBytes < 1_000_000
            ? environment.minimumReportedBytes
            : max(minimumBytes, environment.minimumReportedBytes)

        return try Self.entries.compactMap { entry in
            try Task.checkCancellation()
            let path = PathValidator.normalize(environment.homePath(entry.relativePath))
            // Never follow symlinks when inspecting managed directories.
            guard AppSupportCacheRules.verifyRealDirectoryChain(path, below: home) != nil else { return nil }

            let summary = try walker.measure(at: path)
            guard summary.allocatedBytes >= threshold else { return nil }
            return ScanItem(
                id: entry.id,
                title: entry.title,
                subtitle: "\(entry.note) · not removed by Sweepit",
                risk: .manual,
                category: .system,
                bytes: summary.allocatedBytes,
                itemCount: summary.itemCount,
                targetPaths: [path],
                iconHint: .folder,
                lastModified: summary.mostRecentModificationDate,
                permissionErrorCount: summary.permissionErrorCount,
                bundleIdentifierHint: entry.bundleID
            )
        }
    }
}
