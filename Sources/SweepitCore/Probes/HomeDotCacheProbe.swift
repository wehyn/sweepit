import Darwin
import Foundation

/// Inspects top-level directories inside `~/.cache` using `HomeCacheRules` and splits them into
/// a Safe regenerating tool-caches item and a Review models/runtimes item.
public struct HomeDotCacheProbe: StorageProbe {
    public static let probeID = "home-dot-cache"
    public static let safeItemID = "home-cache-safe"
    public static let reviewItemID = "home-cache-review"

    public let id = HomeDotCacheProbe.probeID

    public init() {}

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let home = PathValidator.normalize(environment.homeDirectory)
        let root = HomeCacheRules.rootPath(in: environment)

        guard let rootDevice = AppSupportCacheRules.verifyRealDirectoryChain(root, below: home) else {
            return []
        }

        var safeChildren: [ScanChildItem] = []
        var safeBytes: Int64 = 0
        var safeItemCount = 0
        var safeNewest: Date?
        var safePermissionErrors = 0

        var reviewChildren: [ScanChildItem] = []
        var reviewBytes: Int64 = 0
        var reviewItemCount = 0
        var reviewNewest: Date?
        var reviewPermissionErrors = 0

        let failure = try POSIXWalk.forEachEntry(in: root) { name in
            try Task.checkCancellation()
            guard let tier = HomeCacheRules.classify(entryName: name) else { return }

            let childPath = POSIXWalk.childPath(root, name)
            guard case let .success(st) = POSIXWalk.lstatEntry(childPath),
                  (st.st_mode & S_IFMT) == S_IFDIR,
                  st.st_dev == rootDevice
            else { return }

            let summary = try walker.measure(at: childPath)
            guard summary.reclaimableBytes >= environment.minimumReportedBytes else { return }

            switch tier {
            case .safe:
                safeBytes += summary.reclaimableBytes
                safeItemCount += summary.itemCount
                safePermissionErrors += summary.permissionErrorCount
                if let mod = summary.mostRecentModificationDate {
                    safeNewest = safeNewest.map { max($0, mod) } ?? mod
                }
                safeChildren.append(
                    ScanChildItem(
                        id: "\(Self.safeItemID)::\(childPath)",
                        title: name,
                        path: childPath,
                        bytes: summary.reclaimableBytes,
                        itemCount: summary.itemCount,
                        lastModified: summary.mostRecentModificationDate
                    )
                )
            case .review:
                reviewBytes += summary.reclaimableBytes
                reviewItemCount += summary.itemCount
                reviewPermissionErrors += summary.permissionErrorCount
                if let mod = summary.mostRecentModificationDate {
                    reviewNewest = reviewNewest.map { max($0, mod) } ?? mod
                }
                reviewChildren.append(
                    ScanChildItem(
                        id: "\(Self.reviewItemID)::\(childPath)",
                        title: name,
                        path: childPath,
                        bytes: summary.reclaimableBytes,
                        itemCount: summary.itemCount,
                        lastModified: summary.mostRecentModificationDate
                    )
                )
            }
        }

        walker.report(failure)

        var items: [ScanItem] = []

        if !safeChildren.isEmpty && safeBytes >= environment.minimumReportedBytes {
            safeChildren.sort { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let label = safeChildren.count == 1 ? "1 tool cache" : "\(safeChildren.count) tool caches"
            items.append(
                ScanItem(
                    id: Self.safeItemID,
                    title: "Package & tool caches (~/.cache)",
                    subtitle: "\(label) in ~/.cache",
                    risk: .safe,
                    category: .developer,
                    bytes: safeBytes,
                    itemCount: safeItemCount,
                    targetPaths: safeChildren.map(\.path),
                    children: safeChildren,
                    iconHint: .terminal,
                    lastModified: safeNewest,
                    permissionErrorCount: safePermissionErrors
                )
            )
        }

        if !reviewChildren.isEmpty && reviewBytes >= environment.minimumReportedBytes {
            reviewChildren.sort { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let label = reviewChildren.count == 1 ? "1 cache folder" : "\(reviewChildren.count) cache folders"
            items.append(
                ScanItem(
                    id: Self.reviewItemID,
                    title: "Models & runtimes (~/.cache)",
                    subtitle: "\(label) in ~/.cache",
                    risk: .review,
                    category: .developer,
                    bytes: reviewBytes,
                    itemCount: reviewItemCount,
                    targetPaths: reviewChildren.map(\.path),
                    children: reviewChildren,
                    iconHint: .folder,
                    lastModified: reviewNewest,
                    permissionErrorCount: reviewPermissionErrors
                )
            )
        }

        return items
    }
}
