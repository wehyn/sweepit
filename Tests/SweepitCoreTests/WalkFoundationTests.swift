import Darwin
import Foundation
import Testing
@testable import SweepitCore

@Suite("DirectoryWalker sizing and volumes")
struct WalkFoundationTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweepit-foundation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @discardableResult
    private func write(_ root: URL, _ relative: String, bytes: Int = 16_384) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    private func link(_ original: URL, _ root: URL, _ relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: url)
    }

    /// Treats every directory named `Mounted` as the root of another volume.
    private let walkerWithMount = DirectoryWalker(isOnOtherVolume: { path, _, _ in path.hasSuffix("/Mounted") })

    @Test("A fully sparse file uses no disk space")
    func sparseFileIsZeroBytes() throws {
        try withTempDir { root in
            let url = try write(root, "disk.img", bytes: 0)
            try #require(truncate(url.path, 100_000_000) == 0)

            let summary = try DirectoryWalker().measure(at: root.path)
            #expect(summary.allocatedBytes == 0)
            #expect(summary.reclaimableBytes == 0)
            #expect(summary.itemCount == 1)
        }
    }

    @Test("A small ordinary file still counts its allocated block")
    func smallFileCounts() throws {
        try withTempDir { root in
            try write(root, "tiny.txt", bytes: 1)
            #expect(try DirectoryWalker().measure(at: root.path).allocatedBytes > 0)
        }
    }

    @Test("Listing with status matches looking up every path on its own")
    func statListingMatchesLstat() throws {
        try withTempDir { root in
            try write(root, "file.txt")
            try write(root, "..hidden")
            try write(root, "naïve 名前 🧹.log")
            try write(root, String(repeating: "n", count: 255))
            try write(root, "folder/inner.txt")
            let fm = FileManager.default
            try fm.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: "folder")
            try fm.createSymbolicLink(atPath: root.path + "/broken", withDestinationPath: "missing")

            var expected: [String: POSIXWalk.FileIdentity] = [:]
            POSIXWalk.forEachEntry(in: root.path) { name in
                if case let .success(st) = POSIXWalk.lstatEntry(POSIXWalk.childPath(root.path, name)) {
                    expected[name] = POSIXWalk.FileIdentity(st)
                }
            }
            var found: [String: POSIXWalk.FileIdentity] = [:]
            var links: Set<String> = []
            POSIXWalk.forEachStat(in: root.path) { entry in
                #expect(entry.path == root.path + "/" + entry.name)
                guard case let .success(st) = entry.status else { return }
                found[entry.name] = POSIXWalk.FileIdentity(st)
                if (st.st_mode & S_IFMT) == S_IFLNK { links.insert(entry.name) }
            }
            #expect(found == expected)
            #expect(found.count == 7)
            #expect(links == ["link", "broken"])
            #expect(POSIXWalk.forEachStat(in: root.path + "/missing") { _ in }?.code == ENOENT)
        }
    }

    @Test("Listing only folders leaves out files and symlinks, and the default leaves out nothing")
    func directoriesOnlyListing() throws {
        try withTempDir { root in
            try write(root, "file.txt")
            try write(root, "folder/inner.txt")
            try write(root, ".hidden/inner.txt")
            let fm = FileManager.default
            try fm.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: "folder")
            try fm.createSymbolicLink(atPath: root.path + "/broken", withDestinationPath: "missing")

            func listed(directoriesOnly: Bool) -> (names: Set<String>, stats: Set<String>) {
                var names: Set<String> = []
                var stats: Set<String> = []
                POSIXWalk.forEachEntry(in: root.path, directoriesOnly: directoriesOnly) { names.insert($0) }
                POSIXWalk.forEachStat(in: root.path, directoriesOnly: directoriesOnly) { entry in
                    if case .success = entry.status { stats.insert(entry.name) }
                }
                return (names, stats)
            }
            let folders = listed(directoriesOnly: true)
            #expect(folders.names == ["folder", ".hidden"])
            #expect(folders.stats == ["folder", ".hidden"])
            let all = listed(directoriesOnly: false)
            #expect(all.names == ["file.txt", "folder", ".hidden", "link", "broken"])
            #expect(all.stats == all.names)

            var byDefault: Set<String> = []
            POSIXWalk.forEachEntry(in: root.path) { byDefault.insert($0) }
            #expect(byDefault == all.names)
            byDefault = []
            POSIXWalk.forEachStat(in: root.path) { byDefault.insert($0.name) }
            #expect(byDefault == all.names)

            let missing = root.path + "/missing"
            #expect(POSIXWalk.forEachEntry(in: missing, directoriesOnly: true) { _ in }?.code == ENOENT)
            #expect(POSIXWalk.forEachStat(in: missing, directoriesOnly: true) { _ in }?.code == ENOENT)
        }
    }

    @Test("Entries of unknown type are still looked up when listing only folders")
    func unknownTypeMayBeDirectory() {
        #expect(POSIXWalk.mayBeDirectory(UInt8(DT_DIR)))
        #expect(POSIXWalk.mayBeDirectory(UInt8(DT_UNKNOWN)))
        for type in [DT_REG, DT_LNK, DT_FIFO, DT_SOCK, DT_CHR, DT_BLK, DT_WHT] {
            #expect(!POSIXWalk.mayBeDirectory(UInt8(type)))
        }
    }

    @Test("Entries of a folder that may be listed but not entered count as permission errors")
    func unsearchableFolder() throws {
        try withTempDir { root in
            try write(root, "locked/file.dat")
            let locked = root.appendingPathComponent("locked").path
            try #require(chmod(locked, 0o400) == 0)
            defer { chmod(locked, 0o700) }

            let summary = try DirectoryWalker().measure(at: root.path)
            #expect(summary.permissionErrorCount == 1)
            #expect(summary.itemCount == 0)
        }
    }

    @Test("Hard-linked files are reclaimable only when every link is inside the walk")
    func reclaimableNeedsEveryLink() throws {
        try withTempDir { root in
            let shared = try write(root, "store/shared.dat")
            try link(shared, root, "project/shared.dat")
            let whole = try write(root, "store/whole.dat")
            try link(whole, root, "store/copy/whole.dat")
            let plain = try write(root, "store/plain.dat")

            let one = try DirectoryWalker().measure(at: plain.path).allocatedBytes
            let store = try DirectoryWalker().measure(at: root.appendingPathComponent("store").path)
            #expect(store.allocatedBytes == one * 3)
            #expect(store.reclaimableBytes == one * 2)

            let everything = try DirectoryWalker().measure(at: root.path)
            #expect(everything.allocatedBytes == one * 3)
            #expect(everything.reclaimableBytes == one * 3)

            let single = try DirectoryWalker().measure(at: shared.path)
            #expect(single.allocatedBytes == one)
            #expect(single.reclaimableBytes == 0)
        }
    }

    @Test("Skips directories on another volume and reports them")
    func skipsOtherVolumes() throws {
        try withTempDir { root in
            let own = try write(root, "sub/own.dat")
            #expect(try walkerWithMount.measure(at: root.path).containsOtherVolume == false)

            try write(root, "sub/Mounted/foreign.dat")
            let summary = try walkerWithMount.measure(at: root.path)
            #expect(summary.containsOtherVolume)
            #expect(summary.itemCount == 1)
            #expect(summary.allocatedBytes == (try DirectoryWalker().measure(at: own.path).allocatedBytes))
        }
    }

    @Test("The default walker compares real device numbers")
    func detectsRealOtherVolume() throws {
        // `/dev` is always its own file system. Depth 1 only lists `/`.
        #expect(try DirectoryWalker().measure(at: "/", maxDepth: 1).containsOtherVolume)

        try withTempDir { root in
            try write(root, "sub/file.dat")
            #expect(try DirectoryWalker().measure(at: root.path).containsOtherVolume == false)
        }
    }

    @Test("Packages matched at the depth limit pass on reclaimable bytes and other volumes")
    func packagesPropagateNewFields() throws {
        try withTempDir { root in
            let shared = try write(root, "outside/shared.dat")
            try link(shared, root, "downloads/Tool.pkg/shared.dat")
            let plain = try write(root, "downloads/Tool.pkg/plain.dat")
            try write(root, "downloads/Tool.pkg/Mounted/foreign.dat")

            let one = try DirectoryWalker().measure(at: plain.path).allocatedBytes
            let summary = try walkerWithMount.measure(
                at: root.appendingPathComponent("downloads").path,
                maxDepth: 1,
                allowedExtensions: ["pkg"]
            )
            #expect(summary.allocatedBytes == one * 2)
            #expect(summary.reclaimableBytes == one)
            #expect(summary.containsOtherVolume)
        }
    }
}

@Suite("ScanItem removal rule")
struct ScanItemRemovalRuleTests {
    private func item(
        id: String = "item",
        risk: RiskTier,
        requiresAdmin: Bool = false,
        alwaysMovesToTrash: Bool = false
    ) -> ScanItem {
        ScanItem(
            id: id, title: "Item", subtitle: "", risk: risk, category: .caches, bytes: 1, itemCount: 1,
            targetPaths: [], iconHint: .folder, requiresAdmin: requiresAdmin, alwaysMovesToTrash: alwaysMovesToTrash
        )
    }

    @Test("Review items follow the setting unless they always move to the Trash")
    func reviewItems() {
        #expect(item(risk: .review).movesToTrash(trashReviewItems: true))
        #expect(!item(risk: .review).movesToTrash(trashReviewItems: false))
        #expect(item(risk: .review, alwaysMovesToTrash: true).movesToTrash(trashReviewItems: false))
    }

    @Test("Safe, manual, admin and Trash items never move to the Trash", arguments: [true, false])
    func permanentItems(trashReviewItems: Bool) {
        let items = [
            item(risk: .safe, alwaysMovesToTrash: true),
            item(risk: .manual, alwaysMovesToTrash: true),
            item(risk: .review, requiresAdmin: true, alwaysMovesToTrash: true),
            item(id: ScanItem.trashItemID, risk: .review, alwaysMovesToTrash: true)
        ]
        for item in items {
            #expect(!item.movesToTrash(trashReviewItems: trashReviewItems))
        }
    }

    @Test("Only the Trash is left out of bulk selection, and its ID matches the probe")
    func trashIsSelectedByHand() {
        let trash = item(id: TrashProbe().id, risk: .safe)
        #expect(trash.isTrash)
        #expect(trash.isSelectedOnlyByHand)
        #expect(!item(risk: .safe).isSelectedOnlyByHand)
        #expect(!item(risk: .review).isTrash)
    }
}
