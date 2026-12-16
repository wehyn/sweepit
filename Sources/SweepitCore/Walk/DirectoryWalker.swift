import Darwin
import Foundation

/// Result of measuring a directory or file set on disk.
public struct WalkSummary: Equatable, Sendable {
    public let allocatedBytes: Int64
    public let itemCount: Int
    public let mostRecentModificationDate: Date?
    public let permissionErrorCount: Int
    public let matchedPaths: [String]

    public init(
        allocatedBytes: Int64 = 0,
        itemCount: Int = 0,
        mostRecentModificationDate: Date? = nil,
        permissionErrorCount: Int = 0,
        matchedPaths: [String] = []
    ) {
        self.allocatedBytes = allocatedBytes
        self.itemCount = itemCount
        self.mostRecentModificationDate = mostRecentModificationDate
        self.permissionErrorCount = permissionErrorCount
        self.matchedPaths = matchedPaths
    }

    public static let empty = WalkSummary()
}

/// Fast, symlink-safe, hard-link-aware directory sizer using allocated disk blocks.
public struct DirectoryWalker: Sendable {
    public init() {}

    /// Recursively measures allocated disk space under `rootPath` without following symlinks.
    ///
    /// - Parameters:
    ///   - rootPath: Absolute directory or file path to measure.
    ///   - excludedPaths: Standardized paths to skip entirely (prevents double-counting nested probes).
    ///   - maxDepth: Optional recursion depth limit (`nil` = unlimited, `1` = direct children only).
    ///   - olderThan: Optional cutoff date; when provided, only files modified on or before this date count.
    ///   - allowedExtensions: Optional lowercase file extensions (e.g. `["dmg", "pkg"]`) to match.
    ///   - collectMatchedPaths: Whether to record individual matched file paths in `matchedPaths`.
    public func measure(
        at rootPath: String,
        excludedPaths: Set<String> = [],
        maxDepth: Int? = nil,
        olderThan cutoffDate: Date? = nil,
        allowedExtensions: Set<String>? = nil,
        collectMatchedPaths: Bool = false
    ) throws -> WalkSummary {
        let standardizedRoot = (rootPath as NSString).standardizingPath

        let rootStat: stat
        switch POSIXWalk.lstatEntry(standardizedRoot) {
        case let .success(st):
            rootStat = st
        case let .failure(failure):
            return failure.isPermissionDenied ? WalkSummary(permissionErrorCount: 1) : .empty
        }

        // Never follow a symlink at the root.
        if (rootStat.st_mode & S_IFMT) == S_IFLNK {
            return .empty
        }

        var seenHardLinks = Set<POSIXWalk.FileIdentity>()
        var totalBytes: Int64 = 0
        var totalCount = 0
        var newestDate: Date?
        var permissionErrors = 0
        var matched: [String] = []

        // Single regular file case.
        if (rootStat.st_mode & S_IFMT) == S_IFREG {
            let fileURL = URL(fileURLWithPath: standardizedRoot)
            let mtime = modificationDate(from: rootStat)
            if matchesFilters(
                url: fileURL,
                mtime: mtime,
                cutoffDate: cutoffDate,
                allowedExtensions: allowedExtensions
            ) {
                totalBytes = POSIXWalk.allocatedBytes(from: rootStat)
                totalCount = 1
                newestDate = mtime
                if collectMatchedPaths {
                    matched.append(standardizedRoot)
                }
            }
            return WalkSummary(
                allocatedBytes: totalBytes,
                itemCount: totalCount,
                mostRecentModificationDate: newestDate,
                permissionErrorCount: 0,
                matchedPaths: matched
            )
        }

        // Iterative DFS stack: (directoryPath, depth)
        var stack: [(String, Int)] = [(standardizedRoot, 0)]
        var visitedCounter = 0

        while let (dirPath, depth) = stack.popLast() {
            visitedCounter += 1
            if visitedCounter.isMultiple(of: 256) {
                try Task.checkCancellation()
            }

            let openFailure = try POSIXWalk.forEachEntry(in: dirPath) { name in
                let childPath = POSIXWalk.childPath(dirPath, name)
                if !excludedPaths.isEmpty && excludedPaths.contains(childPath) {
                    return
                }

                let st: stat
                switch POSIXWalk.lstatEntry(childPath) {
                case let .success(value):
                    st = value
                case let .failure(failure):
                    if failure.isPermissionDenied { permissionErrors += 1 }
                    return
                }

                let modeType = st.st_mode & S_IFMT
                if modeType == S_IFLNK {
                    // Never follow symlinks when sizing or scanning.
                    return
                }

                if modeType == S_IFDIR {
                    if let maxDepth, depth + 1 >= maxDepth {
                        // When limited to direct children, allow matching packages/bundles if extension matches.
                        if let allowedExtensions {
                            let ext = (name as NSString).pathExtension.lowercased()
                            if allowedExtensions.contains(ext) {
                                let sub = try measure(at: childPath, excludedPaths: excludedPaths)
                                totalBytes += sub.allocatedBytes
                                totalCount += 1
                                permissionErrors += sub.permissionErrorCount
                                let mtime = sub.mostRecentModificationDate ?? modificationDate(from: st)
                                newestDate = newer(newestDate, mtime)
                                if collectMatchedPaths {
                                    matched.append(childPath)
                                }
                            }
                        }
                        return
                    }
                    stack.append((childPath, depth + 1))
                } else if modeType == S_IFREG {
                    let mtime = modificationDate(from: st)
                    let childURL = URL(fileURLWithPath: childPath)
                    guard matchesFilters(
                        url: childURL,
                        mtime: mtime,
                        cutoffDate: cutoffDate,
                        allowedExtensions: allowedExtensions
                    ) else {
                        return
                    }

                    // Deduplicate hard-linked files (common in pnpm stores).
                    if st.st_nlink > 1 && !seenHardLinks.insert(POSIXWalk.FileIdentity(st)).inserted {
                        return
                    }

                    totalBytes += POSIXWalk.allocatedBytes(from: st)
                    totalCount += 1
                    newestDate = newer(newestDate, mtime)
                    if collectMatchedPaths {
                        matched.append(childPath)
                    }
                }
            }
            if let openFailure, openFailure.isPermissionDenied {
                permissionErrors += 1
            }
        }

        return WalkSummary(
            allocatedBytes: totalBytes,
            itemCount: totalCount,
            mostRecentModificationDate: newestDate,
            permissionErrorCount: permissionErrors,
            matchedPaths: matched
        )
    }

    private func modificationDate(from st: stat) -> Date {
        let ts = st.st_mtimespec
        let seconds = TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000
        return Date(timeIntervalSince1970: seconds)
    }

    private func newer(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?): max(l, r)
        case let (l?, nil): l
        case let (nil, r?): r
        case (nil, nil): nil
        }
    }

    private func matchesFilters(
        url: URL,
        mtime: Date,
        cutoffDate: Date?,
        allowedExtensions: Set<String>?
    ) -> Bool {
        if let cutoffDate, mtime > cutoffDate {
            return false
        }
        if let allowedExtensions {
            let ext = url.pathExtension.lowercased()
            if !allowedExtensions.contains(ext) {
                return false
            }
        }
        return true
    }
}
