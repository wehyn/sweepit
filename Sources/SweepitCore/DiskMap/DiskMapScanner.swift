import Darwin
import Foundation
import Synchronization

/// Builds `DiskTreeNode` hierarchies for the Disk Map. Read-only: never modifies the filesystem.
///
/// - Never follows symlinks (`lstat` everywhere) and never leaves the root's volume (`st_dev`).
/// - Sizes by allocated blocks and counts each hard-linked inode once per scan.
/// - Materializes children down to `maxTreeDepth`; deeper levels (and bundles below the root) are
///   summed in full but marked `hasUnloadedChildren` so drill-down can scan them on demand.
/// - Checks for cancellation cooperatively while walking.
public struct DiskMapScanner: Sendable {
    public let maxTreeDepth: Int
    public let maxConcurrentWorkers: Int

    private static let bundleExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "kext", "plugin", "xpc",
        "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "logicx",
        "xcarchive", "sparsebundle", "utm", "vmwarevm", "pvm"
    ]

    public init(maxTreeDepth: Int = 2, maxConcurrentWorkers: Int = 4) {
        self.maxTreeDepth = max(1, maxTreeDepth)
        self.maxConcurrentWorkers = max(1, maxConcurrentWorkers)
    }

    /// Streams progressive snapshots while top-level entries finish sizing, ending with a complete one.
    /// Cancelling the consuming task stops the scan.
    public func scanStream(rootPath: String) -> AsyncStream<DiskMapSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                if let final = try? await scan(rootPath: rootPath, onProgress: { continuation.yield($0) }) {
                    continuation.yield(final)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Scans `rootPath` and returns the complete snapshot. Throws `CancellationError` when cancelled.
    @concurrent
    public func scan(
        rootPath: String,
        onProgress: @Sendable (DiskMapSnapshot) -> Void = { _ in }
    ) async throws -> DiskMapSnapshot {
        try Task.checkCancellation()
        let started = Date()
        let root = DiskTreeNode.standardizedPath(rootPath)
        let rootName = root == "/" ? "/" : (root as NSString).lastPathComponent

        func finished(_ node: DiskTreeNode, permissionErrors: Int, entries: Int) -> DiskMapSnapshot {
            DiskMapSnapshot(
                root: node,
                durationSeconds: Date().timeIntervalSince(started),
                permissionErrorCount: permissionErrors,
                isComplete: true,
                completedEntries: entries,
                totalEntries: entries
            )
        }

        let emptyRoot = DiskTreeNode(name: rootName, path: root, bytes: 0, itemCount: 0, kind: .directory)
        let rootStat: stat
        switch POSIXWalk.lstatEntry(root) {
        case let .success(st):
            rootStat = st
        case let .failure(failure):
            return finished(emptyRoot, permissionErrors: failure.isPermissionDenied ? 1 : 0, entries: 0)
        }

        switch rootStat.st_mode & S_IFMT {
        case S_IFREG:
            let file = DiskTreeNode(
                name: rootName,
                path: root,
                bytes: POSIXWalk.allocatedBytes(from: rootStat),
                itemCount: 1,
                kind: .file
            )
            return finished(file, permissionErrors: 0, entries: 0)
        case S_IFDIR:
            break
        default:
            // Symlinks, devices, sockets: never followed or sized.
            return finished(emptyRoot, permissionErrors: 0, entries: 0)
        }

        let context = WalkContext(rootDevice: rootStat.st_dev, maxTreeDepth: maxTreeDepth)
        let rootKind = Self.kind(forDirectoryNamed: rootName)

        // Files are sized while listing; directories are sized below with bounded concurrency.
        var children: [DiskTreeNode] = []
        var directories: [(name: String, path: String)] = []
        var permissionErrors = 0
        let listFailure = try POSIXWalk.forEachEntry(in: root) { name in
            try context.tick()
            let path = POSIXWalk.childPath(root, name)
            switch context.classify(path) {
            case let .file(bytes):
                children.append(DiskTreeNode(name: name, path: path, bytes: bytes, itemCount: 1, kind: .file))
            case .directory:
                directories.append((name, path))
            case .permissionDenied:
                permissionErrors += 1
            case .skip:
                break
            }
        }
        if let listFailure, listFailure.isPermissionDenied {
            permissionErrors += 1
        }

        let totalEntries = children.count + directories.count
        var lastProgress = Date.distantPast

        func currentRoot() -> DiskTreeNode {
            DiskTreeNode(
                name: rootName,
                path: root,
                bytes: children.reduce(0) { $0 + $1.bytes },
                itemCount: children.reduce(0) { $0 + $1.itemCount },
                kind: rootKind,
                children: children
            )
        }

        try await withThrowingTaskGroup(of: (DiskTreeNode, Int).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < directories.count else { return }
                let entry = directories[nextIndex]
                nextIndex += 1
                let childKind = Self.kind(forDirectoryNamed: entry.name)
                group.addTask {
                    try context.materialize(path: entry.path, name: entry.name, kind: childKind, depth: 1)
                }
            }
            for _ in 0..<maxConcurrentWorkers {
                enqueueNext()
            }
            while let (node, errors) = try await group.next() {
                children.append(node)
                permissionErrors += errors
                enqueueNext()

                let now = Date()
                if children.count < totalEntries && now.timeIntervalSince(lastProgress) >= 0.1 {
                    lastProgress = now
                    onProgress(DiskMapSnapshot(
                        root: currentRoot(),
                        scannedAt: now,
                        durationSeconds: now.timeIntervalSince(started),
                        permissionErrorCount: permissionErrors,
                        isComplete: false,
                        completedEntries: children.count,
                        totalEntries: totalEntries
                    ))
                }
            }
        }

        return finished(currentRoot(), permissionErrors: permissionErrors, entries: totalEntries)
    }

    static func kind(forDirectoryNamed name: String) -> DiskNodeKind {
        bundleExtensions.contains((name as NSString).pathExtension.lowercased()) ? .bundle : .directory
    }
}

/// Per-scan walking state shared by concurrent workers.
private final class WalkContext: Sendable {
    enum Entry {
        case file(bytes: Int64)
        case directory
        case permissionDenied
        case skip
    }

    let rootDevice: dev_t
    let maxTreeDepth: Int
    private let seenHardLinks = Mutex<Set<POSIXWalk.FileIdentity>>([])

    init(rootDevice: dev_t, maxTreeDepth: Int) {
        self.rootDevice = rootDevice
        self.maxTreeDepth = maxTreeDepth
    }

    /// Cheap periodic cancellation check for tight per-entry loops.
    func tick() throws {
        if Task.isCancelled { throw CancellationError() }
    }

    /// Classifies one entry without following symlinks. Regular files that are extra hard links to an
    /// already-counted inode, other volumes, symlinks and special files are skipped.
    func classify(_ path: String) -> Entry {
        let st: stat
        switch POSIXWalk.lstatEntry(path) {
        case let .success(value):
            st = value
        case let .failure(failure):
            return failure.isPermissionDenied ? .permissionDenied : .skip
        }
        guard st.st_dev == rootDevice else { return .skip }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFREG:
            if st.st_nlink > 1 {
                let isFirstLink = seenHardLinks.withLock { $0.insert(POSIXWalk.FileIdentity(st)).inserted }
                guard isFirstLink else { return .skip }
            }
            return .file(bytes: POSIXWalk.allocatedBytes(from: st))
        default:
            return .skip
        }
    }

    /// Builds the node for directory `path` at `depth`, returning it with its permission error count.
    func materialize(path: String, name: String, kind: DiskNodeKind, depth: Int) throws -> (DiskTreeNode, Int) {
        try tick()
        if depth >= maxTreeDepth || kind == .bundle {
            let summary = try measure(path)
            let node = DiskTreeNode(
                name: name,
                path: path,
                bytes: summary.bytes,
                itemCount: summary.items,
                kind: kind,
                hasUnloadedChildren: summary.hasEntries
            )
            return (node, summary.permissionErrors)
        }

        var children: [DiskTreeNode] = []
        var permissionErrors = 0
        let failure = try POSIXWalk.forEachEntry(in: path) { childName in
            try tick()
            let childPath = POSIXWalk.childPath(path, childName)
            switch classify(childPath) {
            case let .file(bytes):
                children.append(DiskTreeNode(name: childName, path: childPath, bytes: bytes, itemCount: 1, kind: .file))
            case .directory:
                let childKind = DiskMapScanner.kind(forDirectoryNamed: childName)
                let (child, errors) = try materialize(path: childPath, name: childName, kind: childKind, depth: depth + 1)
                children.append(child)
                permissionErrors += errors
            case .permissionDenied:
                permissionErrors += 1
            case .skip:
                break
            }
        }
        if let failure, failure.isPermissionDenied {
            permissionErrors += 1
        }

        let node = DiskTreeNode(
            name: name,
            path: path,
            bytes: children.reduce(0) { $0 + $1.bytes },
            itemCount: children.reduce(0) { $0 + $1.itemCount },
            kind: kind,
            children: children
        )
        return (node, permissionErrors)
    }

    /// Sums a whole subtree iteratively without building nodes.
    private func measure(_ rootPath: String) throws -> (bytes: Int64, items: Int, permissionErrors: Int, hasEntries: Bool) {
        var bytes: Int64 = 0
        var items = 0
        var permissionErrors = 0
        var hasEntries = false
        var stack = [rootPath]
        var visited = 0

        while let dirPath = stack.popLast() {
            let failure = try POSIXWalk.forEachEntry(in: dirPath) { name in
                visited += 1
                if visited.isMultiple(of: 512) { try tick() }
                let path = POSIXWalk.childPath(dirPath, name)
                switch classify(path) {
                case let .file(fileBytes):
                    hasEntries = true
                    bytes += fileBytes
                    items += 1
                case .directory:
                    hasEntries = true
                    stack.append(path)
                case .permissionDenied:
                    permissionErrors += 1
                case .skip:
                    break
                }
            }
            if let failure, failure.isPermissionDenied {
                permissionErrors += 1
            }
        }
        return (bytes, items, permissionErrors, hasEntries)
    }
}
