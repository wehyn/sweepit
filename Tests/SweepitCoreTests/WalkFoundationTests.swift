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
