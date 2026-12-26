import Darwin
import Foundation

/// Result of measuring a directory or file set on disk.
public struct WalkSummary: Equatable, Sendable {
    public let allocatedBytes: Int64
    /// Like `allocatedBytes`, but a hard-linked file counts only when all of its links were found in the walk.
    /// Deleting some of a file's links frees nothing.
    public let reclaimableBytes: Int64
    public let itemCount: Int
    public let mostRecentModificationDate: Date?
    public let permissionErrorCount: Int
    public let matchedPaths: [String]
    /// `true` when a directory on another volume was found (and skipped) inside the root.
    public let containsOtherVolume: Bool

    /// `reclaimableBytes` defaults to `allocatedBytes`.
    public init(
        allocatedBytes: Int64 = 0,
        reclaimableBytes: Int64? = nil,
        itemCount: Int = 0,
        mostRecentModificationDate: Date? = nil,
        permissionErrorCount: Int = 0,
        matchedPaths: [String] = [],
        containsOtherVolume: Bool = false
    ) {
        self.allocatedBytes = allocatedBytes
        self.reclaimableBytes = reclaimableBytes ?? allocatedBytes
        self.itemCount = itemCount
        self.mostRecentModificationDate = mostRecentModificationDate
        self.permissionErrorCount = permissionErrorCount
        self.matchedPaths = matchedPaths
        self.containsOtherVolume = containsOtherVolume
    }

    public static let empty = WalkSummary()
}

/// Fast, symlink-safe, hard-link-aware directory sizer using allocated disk blocks.
public struct DirectoryWalker: Sendable {
    typealias OtherVolumeCheck = @Sendable (_ path: String, _ st: stat, _ rootDevice: dev_t) -> Bool

    private let isOnOtherVolume: OtherVolumeCheck
    /// Reads folders with `forEachStatInBulk`. Off unless asked for: only scans that show sizes turn it on, and
    /// nothing that runs before or during a removal may.
    let readsInBulk: Bool
    /// Called with how many files or folders could not be read for lack of permission. `ScanEngine` uses it to tell an empty
    /// result from a check that could not look.
    var onUnreadable: (@Sendable (Int) -> Void)?

    public init(readsInBulk: Bool = false) {
        self.init(
            readsInBulk: readsInBulk,
            isOnOtherVolume: { _, st, rootDevice in POSIXWalk.isOnOtherVolume(st, rootDevice: rootDevice) }
        )
    }

    /// Lets tests simulate a mounted volume without mounting anything.
    init(readsInBulk: Bool = false, isOnOtherVolume: @escaping OtherVolumeCheck) {
        self.readsInBulk = readsInBulk
        self.isOnOtherVolume = isOnOtherVolume
    }

    /// Recursively measures allocated disk space under `rootPath` without following symlinks or leaving its volume.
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
        let summary = try walk(
            rootPath, excludedPaths: excludedPaths, maxDepth: maxDepth, olderThan: cutoffDate,
            allowedExtensions: allowedExtensions, collectMatchedPaths: collectMatchedPaths
        )
        if summary.permissionErrorCount > 0 { onUnreadable?(summary.permissionErrorCount) }
        return summary
    }

    /// For folders that are listed without `measure`. A missing folder is not a problem.
    func reportIfUnreadable(_ folder: String) {
        guard onUnreadable != nil else { return }
        report(POSIXWalk.openFailure(folder))
    }

    /// For the result of listing a folder with `POSIXWalk`.
    func report(_ failure: POSIXFailure?) {
        if let failure, failure.isPermissionDenied { onUnreadable?(1) }
    }

    private func walk(
        _ rootPath: String,
        excludedPaths: Set<String>,
        maxDepth: Int?,
        olderThan cutoffDate: Date?,
        allowedExtensions: Set<String>?,
        collectMatchedPaths: Bool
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

        var hardLinksFound: [POSIXWalk.FileIdentity: Int] = [:]
        var totalBytes: Int64 = 0
        var reclaimableBytes: Int64 = 0
        var containsOtherVolume = false
        var totalCount = 0
        var newestDate: Date?
        var permissionErrors = 0
        var matched: [String] = []

        // Single regular file case.
        if (rootStat.st_mode & S_IFMT) == S_IFREG {
            let mtime = modificationDate(from: rootStat)
            if matchesFilters(
                name: (standardizedRoot as NSString).lastPathComponent,
                mtime: mtime,
                cutoffDate: cutoffDate,
                allowedExtensions: allowedExtensions
            ) {
                totalBytes = POSIXWalk.allocatedBytes(from: rootStat)
                reclaimableBytes = rootStat.st_nlink > 1 ? 0 : totalBytes
                totalCount = 1
                newestDate = mtime
                if collectMatchedPaths {
                    matched.append(standardizedRoot)
                }
            }
            return WalkSummary(
                allocatedBytes: totalBytes,
                reclaimableBytes: reclaimableBytes,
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

            let openFailure = try forEachStat(in: dirPath) { entry in
                if !excludedPaths.isEmpty && excludedPaths.contains(entry.path) {
                    return
                }

                let st: stat
                switch entry.status {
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
                    let childPath = entry.path
                    if isOnOtherVolume(childPath, st, rootStat.st_dev) {
                        containsOtherVolume = true
                        return
                    }
                    if let maxDepth, depth + 1 >= maxDepth {
                        // When limited to direct children, allow matching packages/bundles if extension matches.
                        if let allowedExtensions {
                            let ext = (entry.name as NSString).pathExtension.lowercased()
                            if allowedExtensions.contains(ext) {
                                let sub = try measure(at: childPath, excludedPaths: excludedPaths)
                                totalBytes += sub.allocatedBytes
                                reclaimableBytes += sub.reclaimableBytes
                                containsOtherVolume = containsOtherVolume || sub.containsOtherVolume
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
                    guard matchesFilters(
                        name: entry.name,
                        mtime: mtime,
                        cutoffDate: cutoffDate,
                        allowedExtensions: allowedExtensions
                    ) else {
                        return
                    }

                    let bytes = POSIXWalk.allocatedBytes(from: st)
                    if st.st_nlink > 1 {
                        let linksFound = hardLinksFound[POSIXWalk.FileIdentity(st), default: 0] + 1
                        hardLinksFound[POSIXWalk.FileIdentity(st)] = linksFound
                        if linksFound == Int(st.st_nlink) { reclaimableBytes += bytes }
                        // Deduplicate hard-linked files (common in pnpm stores).
                        if linksFound > 1 { return }
                    } else {
                        reclaimableBytes += bytes
                    }

                    totalBytes += bytes
                    totalCount += 1
                    newestDate = newer(newestDate, mtime)
                    if collectMatchedPaths {
                        matched.append(entry.path)
                    }
                }
            }
            if let openFailure, openFailure.isPermissionDenied {
                permissionErrors += 1
            }
        }

        return WalkSummary(
            allocatedBytes: totalBytes,
            reclaimableBytes: reclaimableBytes,
            itemCount: totalCount,
            mostRecentModificationDate: newestDate,
            permissionErrorCount: permissionErrors,
            matchedPaths: matched,
            containsOtherVolume: containsOtherVolume
        )
    }

    private func forEachStat(
        in folder: String, _ body: (POSIXWalk.StatEntry) throws -> Void
    ) rethrows -> POSIXFailure? {
        readsInBulk
            ? try POSIXWalk.forEachStatInBulk(in: folder, body)
            : try POSIXWalk.forEachStat(in: folder, body)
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
        name: @autoclosure () -> String,
        mtime: Date,
        cutoffDate: Date?,
        allowedExtensions: Set<String>?
    ) -> Bool {
        if let cutoffDate, mtime > cutoffDate {
            return false
        }
        if let allowedExtensions {
            let ext = (name() as NSString).pathExtension.lowercased()
            if !allowedExtensions.contains(ext) {
                return false
            }
        }
        return true
    }
}
