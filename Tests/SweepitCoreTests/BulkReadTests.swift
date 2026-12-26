import Darwin
import Foundation
import Testing
@testable import SweepitCore

@Suite("Reading folders in bulk")
struct BulkReadTests {
    private func withTempDir(_ body: (String) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-bulk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir.path)
    }

    private func write(_ path: String, bytes: Int = 16_384) throws {
        try Data(repeating: 0x41, count: bytes).write(to: URL(fileURLWithPath: path))
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    /// Everything the walker uses of an entry, as text.
    private func describe(_ status: Result<stat, POSIXFailure>) -> String {
        switch status {
        case let .failure(failure): "error \(failure.code)"
        case let .success(st):
            "\(st.st_mode & S_IFMT) \(st.st_dev) \(st.st_ino) \(st.st_nlink) \(st.st_blocks) "
                + "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        }
    }

    private func oneByOne(_ folder: String) -> [String] {
        var found: [String] = []
        POSIXWalk.forEachStat(in: folder) { found.append("\($0.name) \(describe($0.status))") }
        return found.sorted()
    }

    /// Sorted, not a set, so an entry reported twice shows.
    private func inBulk(_ folder: String, read: POSIXWalk.BulkRead = POSIXWalk.readBulk) -> [String] {
        var found: [String] = []
        let failure = POSIXWalk.forEachStatInBulk(in: folder, read: read) {
            found.append("\($0.name) \(describe($0.status))")
        }
        #expect(failure == nil)
        return found.sorted()
    }

    @Test("Both readers agree on every kind of entry")
    func readersAgree() throws {
        try withTempDir { root in
            try write(root + "/plain")
            try write(root + "/empty", bytes: 0)
            try write(root + "/one byte", bytes: 1)
            try write(root + "/..hidden")
            try write(root + "/naïve 名前 🧹\n.log")
            try write(root + "/" + String(repeating: "n", count: 255))
            try write(root + "/" + String(repeating: "名", count: 255))
            try write(root + "/sparse", bytes: 1)
            try #require(truncate(root + "/sparse", 100_000_000) == 0)
            try #require(Darwin.link(root + "/plain", root + "/hard link") == 0)
            try #require(symlink("folder", root + "/link") == 0)
            try #require(symlink("missing", root + "/broken") == 0)
            try #require(mkfifo(root + "/pipe", 0o600) == 0)
            let fork = [UInt8](repeating: 7, count: 50_000)
            try #require(setxattr(root + "/one byte", "com.apple.ResourceFork", fork, fork.count, 0, 0) == 0)
            try write(root + "/to compress", bytes: 1_000_000)
            try run("/usr/bin/ditto", "--noclone", "--hfsCompression", root + "/to compress", root + "/compressed")
            var compressed = stat()
            try #require(lstat(root + "/compressed", &compressed) == 0)
            #expect(compressed.st_flags & UInt32(UF_COMPRESSED) != 0)
            for (name, mode) in [("folder", 0o700), ("closed", 0o000), ("listable", 0o400)] as [(String, mode_t)] {
                try #require(mkdir(root + "/" + name, 0o700) == 0)
                try write(root + "/\(name)/inner")
                try #require(chmod(root + "/" + name, mode) == 0)
            }
            defer { for name in ["closed", "listable"] { chmod(root + "/" + name, 0o700) } }

            #expect(inBulk(root) == oneByOne(root))
            #expect(inBulk(root).count == 17)
            #expect(inBulk(root + "/listable") == ["inner error \(EACCES)"])
            #expect(POSIXWalk.forEachStatInBulk(in: root + "/closed") { _ in }?.code == EACCES)
            #expect(POSIXWalk.forEachStatInBulk(in: root + "/missing") { _ in }?.code == ENOENT)
            #expect(try DirectoryWalker(readsInBulk: true).measure(at: root) == DirectoryWalker().measure(at: root))
        }
    }

    @Test("Folders on other volumes are still recognized")
    func otherVolumes() throws {
        // `/dev` is always its own file system.
        #expect(try DirectoryWalker(readsInBulk: true).measure(at: "/", maxDepth: 1).containsOtherVolume)
    }

    /// More entries than one buffer holds, with hard links so that counting twice would show in the sizes.
    private func makeLargeFolder(_ root: String) throws {
        for index in 0..<600 { try write(root + "/a file with quite a long name \(index)", bytes: 1) }
        for index in 0..<100 {
            try #require(Darwin.link(root + "/a file with quite a long name \(index)", root + "/link \(index)") == 0)
        }
    }

    @Test("Folders larger than one buffer are read to the end")
    func largeFolder() throws {
        try withTempDir { root in
            try makeLargeFolder(root)
            var calls = 0
            let found = inBulk(root) { folder, buffer in
                calls += 1
                return POSIXWalk.readBulk(folder, into: buffer)
            }
            #expect(calls > 2)
            #expect(found.count == 700)
            #expect(found == oneByOne(root))
            #expect(try DirectoryWalker(readsInBulk: true).measure(at: root) == DirectoryWalker().measure(at: root))
        }
    }

    @Test("A failed read still gives every entry exactly once", arguments: [1, 2])
    func failedRead(failingCall: Int) throws {
        try withTempDir { root in
            try makeLargeFolder(root)
            var calls = 0
            let found = inBulk(root) { folder, buffer in
                calls += 1
                return calls == failingCall ? -1 : POSIXWalk.readBulk(folder, into: buffer)
            }
            #expect(calls == failingCall)
            #expect(found == oneByOne(root))
        }
    }

    @Test("Malformed data gives every entry exactly once")
    func malformedData() throws {
        // Offsets in an entry: 0 length, 4 returned attributes, 24 name offset, 28 name length.
        let damages: [(offset: Int, value: UInt32)] = [
            (0, 0), (0, 3), (0, 30), (0, .max), (4, 0),
            (24, 0), (24, .max), (24, 0x7fff_ffff), (28, 0), (28, .max)
        ]
        try withTempDir { root in
            try makeLargeFolder(root)
            let expected = oneByOne(root)
            for damage in damages {
                let found = inBulk(root) { folder, buffer in
                    let count = POSIXWalk.readBulk(folder, into: buffer)
                    // The second entry, so that the first has already been passed on.
                    let second = Int(buffer.load(as: UInt32.self))
                    buffer.storeBytes(of: damage.value, toByteOffset: second + damage.offset, as: UInt32.self)
                    return count
                }
                #expect(found == expected, "\(damage)")
            }
            // More entries than the buffer can hold.
            #expect(inBulk(root) { folder, buffer in
                POSIXWalk.readBulk(folder, into: buffer) > 0 ? .max : 0
            } == expected)
        }
    }

    @Test("Files with an error or a missing attribute are looked up")
    func incompleteAttributes() throws {
        try withTempDir { root in
            try write(root + "/file")
            // Offset 16 holds which file attributes were returned.
            let withoutSize = inBulk(root) { folder, buffer in
                let count = POSIXWalk.readBulk(folder, into: buffer)
                if count > 0 { buffer.storeBytes(of: 0, toByteOffset: 16, as: UInt32.self) }
                return count
            }
            #expect(withoutSize == oneByOne(root))

            // An entry as the kernel reports one it could not read: an error and a name, nothing else.
            let common = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_ERROR)
            let fields: [UInt32] = [48, common, 0, 0, 0, 0, UInt32(EIO), 8, 5]
            var calls = 0
            let withError = inBulk(root) { _, buffer in
                calls += 1
                buffer.copyBytes(from: fields.withUnsafeBytes(Array.init) + Array("file\0".utf8))
                return calls == 1 ? 1 : 0
            }
            #expect(calls == 2)
            #expect(withError == oneByOne(root))
        }
    }

    @Test("A file reported as 0 bytes is looked up")
    func zeroBytes() throws {
        for size in [0, 16_384] {
            try withTempDir { root in
                try write(root + "/file", bytes: size)
                let found = inBulk(root) { folder, buffer in
                    let count = POSIXWalk.readBulk(folder, into: buffer)
                    // Offsets: 32 device, 36 type, 40 modified, 56 inode, 64 links, 68 allocated bytes.
                    if count > 0 {
                        let allocated = buffer.loadUnaligned(fromByteOffset: 68, as: Int64.self)
                        #expect(allocated == Int64(size))
                        buffer.storeBytes(of: 0, toByteOffset: 68, as: Int64.self)
                    }
                    return count
                }
                #expect(found == oneByOne(root))
            }
        }
    }

    /// Whether this thread may download files and folders that exist only in the cloud.
    private var cloudFetchPolicy: Int32 {
        getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    }

    /// Runs `body` with a known policy, then puts the old one back, because other tests share the thread.
    private func withCloudFetchPolicy(_ policy: Int32, _ body: () throws -> Void) throws {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let old = cloudFetchPolicy
        try #require(old >= 0)
        defer { setiopolicy_np(type, IOPOL_SCOPE_THREAD, old) }
        try #require(setiopolicy_np(type, IOPOL_SCOPE_THREAD, policy) == 0)
        try body()
    }

    @Test(
        "Bulk reads never download from the cloud, and leave the thread as it was",
        arguments: [IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT, IOPOL_MATERIALIZE_DATALESS_FILES_ON]
    )
    func cloudFetchIsOffDuringBulkReads(before: Int32) throws {
        let off = IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        try withTempDir { root in
            try write(root + "/one")
            try write(root + "/two")
            try withCloudFetchPolicy(before) {
                var inRead: [Int32] = []
                var inBody: [Int32] = []
                POSIXWalk.forEachStatInBulk(in: root, read: { folder, buffer in
                    inRead.append(cloudFetchPolicy)
                    return POSIXWalk.readBulk(folder, into: buffer)
                }, { _ in
                    inBody.append(cloudFetchPolicy)
                    POSIXWalk.forEachStatInBulk(in: root) { _ in }
                    // The nested read must not turn it back on for the rest of this one.
                    inBody.append(cloudFetchPolicy)
                })
                #expect(!inRead.isEmpty && inRead.allSatisfy { $0 == off })
                #expect(inBody == [off, off, off, off])
                #expect(cloudFetchPolicy == before)

                #expect(throws: CancellationError.self) {
                    try POSIXWalk.forEachStatInBulk(in: root) { _ in throw CancellationError() }
                }
                #expect(cloudFetchPolicy == before)

                #expect(POSIXWalk.forEachStatInBulk(in: root + "/missing") { _ in }?.code == ENOENT)
                #expect(cloudFetchPolicy == before)

                var inFallback: [String: Int32] = [:]
                POSIXWalk.forEachStatInBulk(in: root, read: { _, _ in -1 }, { inFallback[$0.name] = cloudFetchPolicy })
                #expect(inFallback == ["one": off, "two": off])
                #expect(cloudFetchPolicy == before)
            }
        }
    }

    @Test("Reading one by one, as the idle check does, leaves cloud downloads alone")
    func cloudFetchIsUnchangedOneByOne() throws {
        try withTempDir { root in
            try write(root + "/file")
            for policy in [IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT, IOPOL_MATERIALIZE_DATALESS_FILES_ON] {
                try withCloudFetchPolicy(policy) {
                    var inBody: [Int32] = []
                    POSIXWalk.forEachStat(in: root) { _ in inBody.append(cloudFetchPolicy) }
                    #expect(inBody == [policy])
                    #expect(cloudFetchPolicy == policy)
                }
            }
        }
    }

    @Test("Only the scans that show sizes read in bulk")
    func whoReadsInBulk() {
        #expect(ScanEngine().walker.readsInBulk)
        #expect(AppInventoryScanner().walker.readsInBulk)

        #expect(!DirectoryWalker().readsInBulk)
        let engine = ReclaimEngine(operationLog: nil)
        #expect(!engine.walker.readsInBulk)
        #expect(!engine.allowingTargets(of: [], projectFolders: []).walker.readsInBulk)
        #expect(!engine.replacingPathValidator(engine.pathValidator).walker.readsInBulk)
    }

    @Test("Files with access rules are looked up, so a scan offers nothing it could not measure before")
    func accessRules() throws {
        try withTempDir { root in
            for name in ["plain", "denied", "allowed"] { try write(root + "/" + name) }
            try run("/bin/chmod", "+a", "everyone deny readattr", root + "/denied")
            try run("/bin/chmod", "+a", "everyone allow read", root + "/allowed")

            let expected = oneByOne(root)
            #expect(expected.contains("denied error \(EACCES)"))
            #expect(inBulk(root) == expected)
            let measured = try DirectoryWalker(readsInBulk: true).measure(at: root)
            #expect(try measured == DirectoryWalker().measure(at: root))
        }
    }

    @Test("A project with a file that can't be looked up is not idle")
    func unreadableFileIsNotIdle() throws {
        try withTempDir { root in
            try write(root + "/main.swift")
            try run("/bin/chmod", "+a", "everyone deny readattr", root + "/main.swift")
            #expect(try ProjectArtifactsProbe.newestSourceModification(in: root, stopAfter: .distantFuture) == nil)
            #expect(try !ProjectArtifactRules.isIdle(activityRoot: root, now: .distantFuture))
        }
    }
}
