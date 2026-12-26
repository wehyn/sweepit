import Foundation
import Synchronization
import Testing
@testable import SweepitCore

private func makeFixtureRoot() throws -> String {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("sweepit-diskmap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return DiskTreeNode.standardizedPath(dir.path)
}

private func writeFile(_ path: String, bytes: Int) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x5A, count: bytes).write(to: url)
}

private func allocated(_ path: String) throws -> Int64 {
    var st = stat()
    guard lstat(path, &st) == 0 else { throw CocoaError(.fileNoSuchFile) }
    return Int64(st.st_blocks) * 512
}

private func node(_ name: String, _ bytes: Int64, kind: DiskNodeKind = .file) -> DiskTreeNode {
    DiskTreeNode(name: name, path: "/fixture/\(name)", bytes: bytes, itemCount: 1, kind: kind)
}

@Suite("SquarifiedTreemapLayout")
struct SquarifiedTreemapLayoutTests {
    private let bounds = TreemapRect(x: 10, y: 20, width: 400, height: 300)
    private let tolerance = 1e-6

    private func overlaps(_ a: TreemapRect, _ b: TreemapRect) -> Bool {
        a.x < b.maxX - tolerance && b.x < a.maxX - tolerance && a.y < b.maxY - tolerance && b.y < a.maxY - tolerance
    }

    @Test("Areas are proportional to weights and tile the bounds exactly")
    func proportionalAreas() {
        let weights: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let rects = SquarifiedTreemapLayout.squarify(weights: weights, in: bounds)
        let total = weights.reduce(0, +)

        #expect(rects.count == weights.count)
        for (weight, rect) in zip(weights, rects) {
            #expect(abs(rect.area - bounds.area * weight / total) < 1e-6)
        }
        #expect(abs(rects.reduce(0) { $0 + $1.area } - bounds.area) < 1e-6)
    }

    @Test("Rects are finite, non-negative, inside bounds and never overlap")
    func boundedAndDisjoint() {
        let weights: [Double] = (1...40).map { Double(($0 * 7919) % 97 + 1) }
        let rects = SquarifiedTreemapLayout.squarify(weights: weights, in: bounds)

        for rect in rects {
            #expect(rect.isValid)
            #expect(rect.x >= bounds.x - tolerance && rect.y >= bounds.y - tolerance)
            #expect(rect.maxX <= bounds.maxX + tolerance && rect.maxY <= bounds.maxY + tolerance)
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                #expect(!overlaps(rects[i], rects[j]), "rects \(i) and \(j) overlap")
            }
        }
    }

    @Test("Empty, zero and invalid inputs produce no visible tiles")
    func emptyInputs() {
        #expect(SquarifiedTreemapLayout.squarify(weights: [], in: bounds).isEmpty)
        let zeros = SquarifiedTreemapLayout.squarify(weights: [0, -1, .nan], in: bounds)
        #expect(zeros.allSatisfy { $0.area == 0 })
        let degenerate = SquarifiedTreemapLayout.squarify(weights: [1, 2], in: TreemapRect(x: 0, y: 0, width: 0, height: 50))
        #expect(degenerate.allSatisfy { $0.area == 0 })

        let layout = SquarifiedTreemapLayout()
        #expect(layout.layout(nodes: [], in: bounds, parentPath: "/fixture").isEmpty)
        #expect(layout.layout(nodes: [node("a", 0)], in: bounds, parentPath: "/fixture").isEmpty)
    }

    @Test("A single node fills the bounds")
    func singleNode() {
        let tiles = SquarifiedTreemapLayout().layout(nodes: [node("only", 42)], in: bounds, parentPath: "/fixture")
        #expect(tiles.count == 1)
        #expect(tiles.first?.rect == bounds)
        #expect(tiles.first?.fraction == 1)
    }

    @Test("Small tail items fold into one Other tile; a lone small item stays visible")
    func groupsTail() {
        let layout = SquarifiedTreemapLayout(maxTileCount: 28, minimumFraction: 0.01)
        let big = (0..<3).map { node("big\($0)", 1_000) }
        let tiny = (0..<5).map { node("tiny\($0)", 1) }

        let tiles = layout.layout(nodes: big + tiny, in: bounds, parentPath: "/fixture")
        #expect(tiles.count == 4)
        let other = tiles.first { $0.node.kind == .otherGroup }
        #expect(other?.node.name == "Other (5 items)")
        #expect(other?.node.bytes == 5)
        #expect(other?.node.children.count == 5)
        #expect(other?.node.isDrillable == false)

        let oneTiny = layout.group(big + [node("tiny", 1)], parentPath: "/fixture")
        #expect(oneTiny.count == 4)
        #expect(!oneTiny.contains { $0.kind == .otherGroup })
    }

    @Test("Tile count is capped even when every item is large enough")
    func capsTileCount() {
        let layout = SquarifiedTreemapLayout(maxTileCount: 10, minimumFraction: 0)
        let nodes = (0..<30).map { node(String(format: "n%02d", $0), 100) }
        let grouped = layout.group(nodes, parentPath: "/fixture")
        #expect(grouped.count == 10)
        #expect(grouped.filter { $0.kind == .otherGroup }.count == 1)
        #expect(grouped.reduce(0) { $0 + $1.bytes } == 3_000)
    }

    @Test("Layout is deterministic regardless of input order")
    func deterministic() {
        let layout = SquarifiedTreemapLayout()
        let nodes = [node("b", 50), node("a", 50), node("c", 120), node("d", 7)]
        let first = layout.layout(nodes: nodes, in: bounds, parentPath: "/fixture")
        let second = layout.layout(nodes: nodes.reversed(), in: bounds, parentPath: "/fixture")
        #expect(first == second)
        #expect(first.map(\.node.name) == ["c", "a", "b", "d"])
    }
}

@Suite("DiskMapScanner")
struct DiskMapScannerTests {
    @Test("Sizes nested folders recursively with allocated blocks")
    func sizesRecursively() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/top.bin", bytes: 10_000)
        try writeFile("\(root)/a/one.bin", bytes: 20_000)
        try writeFile("\(root)/a/b/two.bin", bytes: 30_000)

        let expected = try allocated("\(root)/top.bin") + allocated("\(root)/a/one.bin") + allocated("\(root)/a/b/two.bin")
        let snapshot = try await DiskMapScanner(maxTreeDepth: 3).scan(rootPath: root)

        #expect(snapshot.isComplete)
        #expect(snapshot.root.bytes == expected)
        #expect(snapshot.root.itemCount == 3)
        #expect(snapshot.root.children.map(\.name) == ["a", "top.bin"])
        #expect(snapshot.root.node(atPath: "\(root)/a/b/two.bin")?.kind == .file)
    }

    @Test("Never follows symlinked files or directories")
    func refusesSymlinks() async throws {
        let root = try makeFixtureRoot()
        let outside = try makeFixtureRoot()
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(atPath: outside)
        }
        try writeFile("\(root)/real.bin", bytes: 8_192)
        try writeFile("\(outside)/huge.bin", bytes: 400_000)
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: "\(root)/dir-link", withDestinationPath: outside)
        try fm.createSymbolicLink(atPath: "\(root)/file-link", withDestinationPath: "\(outside)/huge.bin")

        let snapshot = try await DiskMapScanner().scan(rootPath: root)
        #expect(snapshot.root.children.map(\.name) == ["real.bin"])
        #expect(snapshot.root.bytes == (try allocated("\(root)/real.bin")))

        // A symlink given as the root itself is not followed either.
        let linkedRoot = try await DiskMapScanner().scan(rootPath: "\(root)/dir-link")
        #expect(linkedRoot.root.bytes == 0)
        #expect(linkedRoot.root.children.isEmpty)
    }

    @Test("Counts a hard-linked file once, including across depth-truncated folders")
    func deduplicatesHardLinks() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/store/deep/pkg.dat", bytes: 64_000)
        try FileManager.default.createDirectory(atPath: "\(root)/copy/deep", withIntermediateDirectories: true)
        try FileManager.default.linkItem(atPath: "\(root)/store/deep/pkg.dat", toPath: "\(root)/copy/deep/pkg.dat")
        try FileManager.default.linkItem(atPath: "\(root)/store/deep/pkg.dat", toPath: "\(root)/top-link.dat")

        let single = try allocated("\(root)/store/deep/pkg.dat")
        for depth in [1, 2, 4] {
            let snapshot = try await DiskMapScanner(maxTreeDepth: depth).scan(rootPath: root)
            #expect(snapshot.root.bytes == single, "depth \(depth)")
            #expect(snapshot.root.itemCount == 1, "depth \(depth)")
        }
    }

    @Test("Truncates below maxTreeDepth but keeps full recursive totals")
    func truncatesDepth() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/a/b/c/d.bin", bytes: 12_000)
        try writeFile("\(root)/a/b/e.bin", bytes: 12_000)
        try FileManager.default.createDirectory(atPath: "\(root)/a/empty", withIntermediateDirectories: true)

        let snapshot = try await DiskMapScanner(maxTreeDepth: 2).scan(rootPath: root)
        let a = try #require(snapshot.root.node(atPath: "\(root)/a"))
        let b = try #require(snapshot.root.node(atPath: "\(root)/a/b"))
        let empty = try #require(snapshot.root.node(atPath: "\(root)/a/empty"))

        #expect(!a.hasUnloadedChildren)
        #expect(b.hasUnloadedChildren)
        #expect(b.children.isEmpty)
        #expect(!empty.hasUnloadedChildren)
        #expect(b.bytes == (try allocated("\(root)/a/b/c/d.bin")) + (try allocated("\(root)/a/b/e.bin")))
        #expect(b.itemCount == 2)

        // Drilling in rescans the truncated folder as a new root with its own children.
        let drilled = try await DiskMapScanner(maxTreeDepth: 2).scan(rootPath: b.path)
        #expect(drilled.root.bytes == b.bytes)
        #expect(drilled.root.children.map(\.name) == ["c", "e.bin"])
    }

    @Test("Treats bundles below the root as opaque, drillable blocks")
    func bundlesAreOpaque() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/Tool.app/Contents/MacOS/tool", bytes: 9_000)

        let snapshot = try await DiskMapScanner(maxTreeDepth: 4).scan(rootPath: root)
        let app = try #require(snapshot.root.children.first)
        #expect(app.kind == .bundle)
        #expect(app.isDrillable)
        #expect(app.hasUnloadedChildren)
        #expect(app.bytes == (try allocated("\(root)/Tool.app/Contents/MacOS/tool")))
    }

    @Test("Stops with CancellationError when the scanning task is cancelled")
    func cancellation() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        for index in 0..<20 {
            try writeFile("\(root)/d\(index)/f.bin", bytes: 100)
        }

        let task = Task { try await DiskMapScanner().scan(rootPath: root) }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test("Streams progress and finishes with a complete snapshot")
    func streams() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        for index in 0..<6 {
            try writeFile("\(root)/d\(index)/f.bin", bytes: 4_096 * (index + 1))
        }

        var snapshots: [DiskMapSnapshot] = []
        for await snapshot in DiskMapScanner(maxConcurrentWorkers: 2).scanStream(rootPath: root) {
            snapshots.append(snapshot)
        }
        let final = try #require(snapshots.last)
        #expect(final.isComplete)
        #expect(final.completedEntries == 6 && final.totalEntries == 6)
        #expect(final.root.children.count == 6)
        #expect(snapshots.dropLast().allSatisfy { !$0.isComplete })
    }

    @Test("A hard link shared by a root file and a folder counts as the root's file")
    func rootFilesClaimHardLinksFirst() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/flat/pkg.dat", bytes: 64_000)
        try FileManager.default.linkItem(atPath: "\(root)/flat/pkg.dat", toPath: "\(root)/top.dat")

        let single = try allocated("\(root)/top.dat")
        for depth in [1, 2] {
            let tree = try await DiskMapScanner(maxTreeDepth: depth).scan(rootPath: root).root
            #expect(tree.node(atPath: "\(root)/top.dat")?.bytes == single, "depth \(depth)")
            let flat = try #require(tree.node(atPath: "\(root)/flat"))
            #expect(flat.bytes == 0 && flat.itemCount == 0 && !flat.hasUnloadedChildren, "depth \(depth)")
        }
    }

    /// Folders of different depths that all share one hard-linked file, next to files, a bundle and an empty folder.
    private func makeLinkedFixture() throws -> String {
        let root = try makeFixtureRoot()
        try writeFile("\(root)/top.bin", bytes: 5_000)
        try writeFile("\(root)/a/pkg.dat", bytes: 64_000)
        for folder in ["a/x", "b", "b/y/deep", "c/z", "Tool.app/Contents", "d"] {
            try writeFile("\(root)/\(folder)/own.bin", bytes: 9_000)
            try FileManager.default.linkItem(atPath: "\(root)/a/pkg.dat", toPath: "\(root)/\(folder)/link.dat")
        }
        for index in 0..<40 {
            try writeFile("\(root)/d/s\(index)/f.bin", bytes: 4_096 * (index % 5 + 1))
        }
        try FileManager.default.createDirectory(atPath: "\(root)/empty", withIntermediateDirectories: true)
        return root
    }

    @Test("Any number of workers gives the same tree")
    func workersDoNotChangeTheTree() async throws {
        let root = try makeLinkedFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        for depth in 1...4 {
            let one = try await DiskMapScanner(maxTreeDepth: depth, maxConcurrentWorkers: 1).scan(rootPath: root)
            #expect(one.root.itemCount == 48, "depth \(depth)")
            for _ in 0..<10 {
                let four = try await DiskMapScanner(maxTreeDepth: depth, maxConcurrentWorkers: 4).scan(rootPath: root)
                #expect(four.root == one.root, "depth \(depth)")
                #expect(four.totalEntries == one.totalEntries)
            }
        }
    }

    @Test("Splitting folders between jobs gives the same tree")
    func splittingDoesNotChangeTheTree() async throws {
        let root = try makeLinkedFixture()
        let locked = "\(root)/d/s0/locked"
        defer {
            chmod(locked, 0o700)
            try? FileManager.default.removeItem(atPath: root)
        }
        // Only empty folders, so just `hasUnloadedChildren` tells that there is something inside.
        for index in 0..<5 {
            try FileManager.default.createDirectory(atPath: "\(root)/hollow/in/e\(index)", withIntermediateDirectories: true)
        }
        try writeFile("\(locked)/hidden.bin", bytes: 9_000)
        try #require(chmod(locked, 0) == 0)

        for depth in 1...4 {
            var whole = DiskMapScanner(maxTreeDepth: depth, maxConcurrentWorkers: 1)
            whole.entriesPerJob = .max
            let expected = try await whole.scan(rootPath: root)
            #expect(expected.root.itemCount == 48, "depth \(depth)")
            #expect(expected.permissionErrorCount == 1, "depth \(depth)")
            if depth < 3 {
                let hollow = expected.root.node(atPath: depth == 1 ? "\(root)/hollow" : "\(root)/hollow/in")
                #expect(hollow?.hasUnloadedChildren == true, "depth \(depth)")
            }
            for workers in [1, 4] {
                for limit in [1, 7] {
                    var split = DiskMapScanner(maxTreeDepth: depth, maxConcurrentWorkers: workers)
                    split.entriesPerJob = limit
                    for _ in 0..<5 {
                        let actual = try await split.scan(rootPath: root)
                        #expect(actual.root == expected.root, "depth \(depth), \(workers) workers, limit \(limit)")
                        #expect(actual.permissionErrorCount == expected.permissionErrorCount)
                        #expect(actual.totalEntries == expected.totalEntries)
                    }
                }
            }
        }
    }

    /// A folder with only empty folders in it: `count` entries to list, then as many folders to open.
    private func makeEmptyFolders(_ count: Int) throws -> (root: String, reader: (Int) -> FolderReader) {
        let root = try makeFixtureRoot()
        for index in 0..<count {
            try FileManager.default.createDirectory(atPath: "\(root)/e\(index)", withIntermediateDirectories: false)
        }
        var st = stat()
        try #require(lstat(root, &st) == 0)
        let device = st.st_dev
        return (root, { FolderReader(rootDevice: device, entriesPerJob: $0) })
    }

    @Test("A job stops at its limit and hands back the folders it did not open, counting empty ones")
    func jobStopsAtLimit() throws {
        let (root, reader) = try makeEmptyFolders(20)
        defer { try? FileManager.default.removeItem(atPath: root) }

        // Opening the root and listing 20 entries makes 21, so 4 more folders are opened.
        let part = try reader(25).read([root], includingSubfolders: true)
        #expect(part.hasSubfolders)
        #expect(Set(part.unreadFolders).count == 16)
        let rest = try reader(25).read(part.unreadFolders, includingSubfolders: true)
        #expect(rest.unreadFolders.isEmpty)
    }

    @Test("A cancelled job stops among empty folders")
    func cancellationAmongEmptyFolders() async throws {
        // Fewer entries than the 512 between two checks, so only opening the folders can reach one.
        let (root, reader) = try makeEmptyFolders(400)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let wholeFolder = reader(.max)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try wholeFolder.read([root], includingSubfolders: true)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // With one level shown and a limit of 1, every folder with subfolders is split into parts.
    @Test("Progress only grows, shows whole folders and counts a hard link once", arguments: [(2, 4_000), (1, 1)])
    func progressCountsLinksOnce(depth: Int, entriesPerJob: Int) async throws {
        let root = try makeLinkedFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let seen = Mutex<[DiskMapSnapshot]>([])
        var scanner = DiskMapScanner(maxTreeDepth: depth)
        scanner.entriesPerJob = entriesPerJob
        let final = try await scanner.scan(rootPath: root) { snapshot in
            seen.withLock { $0.append(snapshot) }
            // Progress comes at most every 0.1 s, so wait to get more than one.
            Thread.sleep(forTimeInterval: 0.11)
        }

        let snapshots = seen.withLock { $0 } + [final]
        #expect(snapshots.count > 2)
        // What each folder holds besides the shared file.
        let ownItems = ["top.bin": 1, "a": 1, "b": 2, "c": 1, "Tool.app": 1, "d": 41, "empty": 0]
        for (previous, next) in zip(snapshots, snapshots.dropFirst()) {
            #expect(previous.completedEntries < next.completedEntries)
            #expect(previous.root.bytes <= next.root.bytes)
        }
        for snapshot in snapshots {
            let children = snapshot.root.children
            #expect(snapshot.totalEntries == 7)
            #expect(snapshot.completedEntries == children.count)
            let hasLink = children.contains { !["top.bin", "empty"].contains($0.name) }
            let own = children.reduce(0) { $0 + (ownItems[$1.name] ?? 0) }
            #expect(snapshot.root.itemCount == own + (hasLink ? 1 : 0))
        }
    }

    @Test("Stops when cancelled while folders are being read")
    func cancellationWhileRunning() async throws {
        let root = try makeLinkedFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let calls = Mutex(0)
        let task = Task {
            try await DiskMapScanner(maxConcurrentWorkers: 1).scan(rootPath: root) { _ in
                calls.withLock { $0 += 1 }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(calls.withLock { $0 } == 1)
    }

    @Test("Missing roots produce an empty, complete snapshot")
    func missingRoot() async throws {
        let snapshot = try await DiskMapScanner().scan(rootPath: "/nonexistent-\(UUID().uuidString)")
        #expect(snapshot.isComplete)
        #expect(snapshot.root.bytes == 0)
    }
}

@Suite("DiskReclaimIndex")
struct DiskReclaimIndexTests {
    private func scanItem(
        _ id: String,
        risk: RiskTier,
        targets: [String],
        children: [ScanChildItem] = [],
        bytes: Int64 = 1_000
    ) -> ScanItem {
        ScanItem(
            id: id,
            title: id,
            subtitle: "",
            risk: risk,
            category: .caches,
            bytes: bytes,
            itemCount: 1,
            targetPaths: targets,
            children: children,
            iconHint: .cache
        )
    }

    @Test("Matches safe/review items and children onto scanned folders, ignoring manual items")
    func matchesScannedTree() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try writeFile("\(root)/DerivedData/x.o", bytes: 5_000)
        try writeFile("\(root)/Caches/com.app.one/c.db", bytes: 5_000)
        try writeFile("\(root)/Caches/com.app.two/c.db", bytes: 5_000)
        try writeFile("\(root)/Backups/b.bin", bytes: 5_000)
        try writeFile("\(root)/Logs/old.log", bytes: 5_000)
        try writeFile("\(root)/Logs/older.log", bytes: 5_000)

        let child = ScanChildItem(id: "caches::one", title: "App One", path: "\(root)/Caches/com.app.one/", bytes: 5_000)
        let snapshot = ScanSnapshot(
            items: [
                scanItem("derived", risk: .safe, targets: ["\(root)/DerivedData"]),
                scanItem("caches", risk: .safe, targets: [child.path], children: [child]),
                scanItem("backups", risk: .review, targets: ["\(root)/Backups"]),
                scanItem("logs", risk: .safe, targets: ["\(root)/Logs/old.log", "\(root)/Logs/older.log"]),
                scanItem("snapshots", risk: .manual, targets: [root]),
                scanItem("empty", risk: .safe, targets: ["\(root)/Logs"], bytes: 0)
            ],
            completedProbes: 1,
            totalProbes: 1,
            isComplete: true
        )
        let index = DiskReclaimIndex(snapshot: snapshot)
        let tree = try await DiskMapScanner(maxTreeDepth: 2).scan(rootPath: root).root

        func match(_ relative: String) throws -> DiskReclaimMatch? {
            index.match(for: try #require(tree.node(atPath: "\(root)/\(relative)")))
        }

        #expect(try match("DerivedData") == DiskReclaimMatch(risk: .safe, scanItemID: "derived", title: "derived"))
        #expect(try match("Backups")?.risk == .review)
        let childMatch = try match("Caches/com.app.one")
        #expect(childMatch?.childID == "caches::one")
        #expect(childMatch?.scanItemID == "caches")
        #expect(try match("Caches/com.app.two") == nil)
        #expect(try match("Caches") == nil)
        // Multi-path items never match one tile, so "+ Clean" cannot queue more than the tile shows.
        #expect(try match("Logs/old.log") == nil)
        #expect(try match("Logs") == nil)
        // Manual items are never matched.
        #expect(index.match(for: tree) == nil)
    }

    @Test("Other groups never match even when their path does")
    func otherGroupNeverMatches() {
        let snapshot = ScanSnapshot(
            items: [scanItem("derived", risk: .safe, targets: ["/fixture"])],
            completedProbes: 1,
            totalProbes: 1,
            isComplete: true
        )
        let other = DiskTreeNode(id: "other::/fixture", name: "Other", path: "/fixture", bytes: 1, itemCount: 1, kind: .otherGroup)
        #expect(DiskReclaimIndex(snapshot: snapshot).match(for: other) == nil)
    }

    @Test("Refreshing a folder drops earlier scans inside it and keeps everything else")
    func replaceFolder() {
        func node(_ path: String, bytes: Int64) -> DiskTreeNode {
            DiskTreeNode(name: path, path: path, bytes: bytes, itemCount: 1, kind: .directory)
        }
        let paths = ["/L", "/L/X", "/L/X/a", "/L/X/a/b", "/L/X2", "/L/Y"]
        var scans = Dictionary(uniqueKeysWithValues: paths.map { ($0, node($0, bytes: 1)) })

        scans.replaceFolder(at: "/L/X", with: node("/L/X", bytes: 2))
        #expect(Set(scans.keys) == ["/L", "/L/X", "/L/X2", "/L/Y"])
        #expect(scans["/L/X"]?.bytes == 2)

        scans.replaceFolder(at: "/", with: node("/", bytes: 3))
        #expect(Set(scans.keys) == ["/"])
    }
}
