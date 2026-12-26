import Darwin
import Foundation
import Synchronization

/// Builds `DiskTreeNode` hierarchies for the Disk Map. Read-only: never modifies the filesystem.
///
/// - Never follows symlinks (`lstat` everywhere) and never leaves the root's volume (`st_dev`).
/// - Sizes by allocated blocks and counts each hard-linked inode once per scan, always in the same place.
/// - Materializes children down to `maxTreeDepth`; deeper levels (and bundles below the root) are
///   summed in full but marked `hasUnloadedChildren` so drill-down can scan them on demand.
/// - Checks for cancellation cooperatively while walking.
public struct DiskMapScanner: Sendable {
    public let maxTreeDepth: Int
    public let maxConcurrentWorkers: Int
    /// A job that sums a folder hands the rest to other jobs after this many entries.
    var entriesPerJob = 4_000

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

        let reader = FolderReader(rootDevice: rootStat.st_dev, entriesPerJob: entriesPerJob)
        let rootKind = Self.kind(forDirectoryNamed: rootName)

        // The root's own files claim their hard links before any folder does.
        let rootContents = try reader.read([root], includingSubfolders: false)
        var rootLinks = Set<UInt64>()
        let files = rootContents.entries.compactMap { $0.file(claiming: &rootLinks) }
        var tree = FolderTree(maxDepth: maxTreeDepth)
        tree.addFolders(from: rootContents.entries, parent: nil)
        let topFolders = tree.folders.indices
        let totalEntries = files.count + topFolders.count

        func rootNode(_ children: [DiskTreeNode]) -> DiskTreeNode {
            DiskTreeNode(
                name: rootName,
                path: root,
                bytes: children.reduce(0) { $0 + $1.bytes },
                itemCount: children.reduce(0) { $0 + $1.itemCount },
                kind: rootKind,
                children: children
            )
        }

        // Progress counts a hard link in whichever finished folder came first. The final tree decides again, in
        // listing order.
        var finishedChildren = files
        var finishedLinks = rootLinks
        var finishedErrors = rootContents.permissionErrors
        var unfinishedParts = [Int](repeating: 1, count: topFolders.count)
        var lastProgress = Date.distantPast

        try await withThrowingTaskGroup(of: (Int, FolderContents).self) { group in
            // Listing a folder appends its subfolders, so `folders` is also the queue.
            var nextIndex = 0
            // The rest of folders that were too big for one job. They go first.
            var splitParts: [(index: Int, paths: [String])] = []
            var running = 0
            func fillWorkers() {
                while running < maxConcurrentWorkers {
                    let index: Int
                    let paths: [String]
                    if let part = splitParts.popLast() {
                        (index, paths) = part
                    } else if nextIndex < tree.folders.count {
                        index = nextIndex
                        paths = [tree.folders[index].path]
                        nextIndex += 1
                    } else {
                        return
                    }
                    let isListed = tree.isListed(index)
                    running += 1
                    group.addTask {
                        try Task.checkCancellation()
                        return (index, try reader.read(paths, includingSubfolders: !isListed))
                    }
                }
            }
            fillWorkers()
            while let (index, contents) = try await group.next() {
                running -= 1
                let top = tree.folders[index].topFolder
                let unread = contents.unreadFolders
                let newParts = min(4, unread.count)
                for part in 0..<newParts {
                    splitParts.append((index, stride(from: part, to: unread.count, by: newParts).map { unread[$0] }))
                }
                unfinishedParts[top] += tree.finish(index, with: contents) + newParts - 1
                fillWorkers()
                guard unfinishedParts[top] == 0 else { continue }
                finishedChildren.append(tree.node(top, claiming: &finishedLinks, permissionErrors: &finishedErrors))

                let now = Date()
                if finishedChildren.count < totalEntries && now.timeIntervalSince(lastProgress) >= 0.1 {
                    lastProgress = now
                    onProgress(DiskMapSnapshot(
                        root: rootNode(finishedChildren),
                        scannedAt: now,
                        durationSeconds: now.timeIntervalSince(started),
                        permissionErrorCount: finishedErrors,
                        isComplete: false,
                        completedEntries: finishedChildren.count,
                        totalEntries: totalEntries
                    ))
                }
            }
        }

        var permissionErrors = rootContents.permissionErrors
        let folders = topFolders.map { tree.node($0, claiming: &rootLinks, permissionErrors: &permissionErrors) }
        return finished(rootNode(files + folders), permissionErrors: permissionErrors, entries: totalEntries)
    }

    static func kind(forDirectoryNamed name: String) -> DiskNodeKind {
        bundleExtensions.contains((name as NSString).pathExtension.lowercased()) ? .bundle : .directory
    }
}

/// What one job found in a folder. Hard links stay apart until the tree is put together, so which tile counts
/// one doesn't depend on which job finished first.
struct FolderContents: Sendable {
    enum Entry: Sendable {
        /// `link` is the inode of a file with more than one hard link.
        case file(DiskTreeNode, link: UInt64?)
        case folder(name: String, path: String)

        /// The file's node, or `nil` for a folder or a hard link that is already counted.
        func file(claiming links: inout Set<UInt64>) -> DiskTreeNode? {
            guard case let .file(node, link) = self else { return nil }
            if let link, !links.insert(link).inserted { return nil }
            return node
        }
    }

    /// Listing order. Only filled when subfolders are left to other jobs; the totals below only when they aren't.
    var entries: [Entry] = []
    var bytes: Int64 = 0
    var items = 0
    var hasSubfolders = false
    var links: [(inode: UInt64, bytes: Int64)] = []
    var permissionErrors = 0
    /// Folders the job found but left for other jobs.
    var unreadFolders: [String] = []

    /// Adds the totals of another job for the same folder.
    mutating func addTotals(of other: FolderContents) {
        bytes += other.bytes
        items += other.items
        hasSubfolders = hasSubfolders || other.hasSubfolders
        links += other.links
        permissionErrors += other.permissionErrors
    }
}

/// The folders the map shows. Each is read by its own job, or by several if only its total is shown.
private struct FolderTree {
    struct Folder {
        let name: String
        let path: String
        let kind: DiskNodeKind
        let depth: Int
        /// Index of the top-level folder this one is in, or its own.
        let topFolder: Int
        var contents = FolderContents()
        /// Where this folder's subfolders start in `folders`. They are in listing order.
        var firstSubfolder = 0
    }

    let maxDepth: Int
    private(set) var folders: [Folder] = []

    init(maxDepth: Int) {
        self.maxDepth = maxDepth
    }

    /// Whether the map shows what is in this folder, rather than only its total.
    func isListed(_ index: Int) -> Bool {
        folders[index].depth < maxDepth && folders[index].kind != .bundle
    }

    mutating func addFolders(from entries: [FolderContents.Entry], parent: Int?) {
        for case let .folder(name, path) in entries {
            folders.append(Folder(
                name: name,
                path: path,
                kind: DiskMapScanner.kind(forDirectoryNamed: name),
                depth: parent.map { folders[$0].depth + 1 } ?? 1,
                topFolder: parent.map { folders[$0].topFolder } ?? folders.count
            ))
        }
    }

    /// Stores what a job found and returns how many subfolders were added to `folders`.
    mutating func finish(_ index: Int, with contents: FolderContents) -> Int {
        guard isListed(index) else {
            folders[index].contents.addTotals(of: contents)
            return 0
        }
        let firstSubfolder = folders.count
        folders[index].contents = contents
        folders[index].firstSubfolder = firstSubfolder
        addFolders(from: contents.entries, parent: index)
        return folders.count - firstSubfolder
    }

    /// Builds the node of a folder whose jobs are all done, leaving out hard links already in `links`.
    func node(_ index: Int, claiming links: inout Set<UInt64>, permissionErrors: inout Int) -> DiskTreeNode {
        let folder = folders[index]
        let contents = folder.contents
        permissionErrors += contents.permissionErrors

        var children: [DiskTreeNode] = []
        var subfolder = folder.firstSubfolder
        for entry in contents.entries {
            if case .folder = entry {
                children.append(node(subfolder, claiming: &links, permissionErrors: &permissionErrors))
                subfolder += 1
            } else if let file = entry.file(claiming: &links) {
                children.append(file)
            }
        }
        var bytes = children.reduce(contents.bytes) { $0 + $1.bytes }
        var items = children.reduce(contents.items) { $0 + $1.itemCount }
        for link in contents.links where links.insert(link.inode).inserted {
            bytes += link.bytes
            items += 1
        }
        return DiskTreeNode(
            name: folder.name,
            path: folder.path,
            bytes: bytes,
            itemCount: items,
            kind: folder.kind,
            children: children,
            hasUnloadedChildren: !isListed(index) && (items > 0 || contents.hasSubfolders)
        )
    }
}

/// Reads folders on the root's volume without following symlinks.
struct FolderReader: Sendable {
    let rootDevice: dev_t
    let entriesPerJob: Int

    /// Lists `paths`, or with `includingSubfolders` sums everything below them without building nodes, up to about
    /// `entriesPerJob` entries. Other volumes, symlinks and special files are left out.
    func read(_ paths: [String], includingSubfolders: Bool) throws -> FolderContents {
        var contents = FolderContents()
        var stack = paths
        var visited = 0
        func countVisit() throws {
            visited += 1
            if visited.isMultiple(of: 512) { try Task.checkCancellation() }
        }

        while let folder = stack.popLast() {
            // Opening a folder is work too, even an empty one.
            try countVisit()
            let failure = try POSIXWalk.forEachStatInBulk(in: folder) { entry in
                try countVisit()
                let st: stat
                switch entry.status {
                case let .success(value):
                    st = value
                case let .failure(failure):
                    if failure.isPermissionDenied { contents.permissionErrors += 1 }
                    return
                }
                guard st.st_dev == rootDevice else { return }
                switch st.st_mode & S_IFMT {
                case S_IFDIR where includingSubfolders:
                    contents.hasSubfolders = true
                    stack.append(entry.path)
                case S_IFDIR:
                    contents.entries.append(.folder(name: entry.name, path: entry.path))
                case S_IFREG:
                    let bytes = POSIXWalk.allocatedBytes(from: st)
                    let isLinked = st.st_nlink > 1
                    if !includingSubfolders {
                        let node = DiskTreeNode(name: entry.name, path: entry.path, bytes: bytes, itemCount: 1, kind: .file)
                        contents.entries.append(.file(node, link: isLinked ? st.st_ino : nil))
                    } else if isLinked {
                        contents.links.append((st.st_ino, bytes))
                    } else {
                        contents.bytes += bytes
                        contents.items += 1
                    }
                default:
                    break
                }
            }
            if let failure, failure.isPermissionDenied { contents.permissionErrors += 1 }
            if visited >= entriesPerJob {
                contents.unreadFolders = stack
                break
            }
        }
        return contents
    }
}
