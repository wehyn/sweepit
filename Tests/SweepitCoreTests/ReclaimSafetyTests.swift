import Foundation
import Testing
@testable import SweepitCore

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) { stored = value }

    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func update(_ body: (inout T) -> Void) { lock.withLock { body(&stored) } }
}

/// Everything lives in one temp folder; the Trash and admin handlers never touch real data.
private struct Fixture {
    let root: URL
    let environment: ProbeEnvironment
    let trashed = Box<[String]>([])
    let adminCalls = Box<[[String]]>([])

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-safety-\(UUID().uuidString)")
        for name in ["home", "sysroot", "trashed", "outside"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        environment = ProbeEnvironment(
            homeDirectory: root.appendingPathComponent("home").path,
            systemRoot: root.appendingPathComponent("sysroot").path,
            minimumReportedBytes: 1,
            localSnapshotLister: { [] }
        )
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func home(_ relative: String) -> String { environment.homePath(relative) }
    func image(_ name: String) -> String {
        environment.systemPath("Library/Developer/CoreSimulator/Images/\(name)")
    }

    @discardableResult
    func write(_ path: String, bytes: Int = 16_384, modifiedAt date: Date? = nil) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try Data(repeating: 0x42, count: bytes).write(to: URL(fileURLWithPath: path))
        if let date { try fm.setAttributes([.modificationDate: date], ofItemAtPath: path) }
        return path
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func item(
        _ paths: [String],
        id: String = "test-item",
        risk: RiskTier = .safe,
        requiresAdmin: Bool = false,
        bundleIDs: [String?] = []
    ) -> ScanItem {
        ScanItem(
            id: id, title: id, subtitle: "", risk: risk, category: .caches, bytes: 1, itemCount: paths.count,
            targetPaths: paths,
            children: zip(paths, bundleIDs).map { path, bundleID in
                ScanChildItem(id: "\(id)::\(path)", title: path, bundleIdentifierHint: bundleID, path: path, bytes: 1)
            },
            iconHint: .cache, requiresAdmin: requiresAdmin
        )
    }

    func engine(
        walker: DirectoryWalker = DirectoryWalker(),
        running: @escaping @Sendable () -> Set<String> = { [] },
        commandLines: @escaping @Sendable () -> [String] = { [] },
        afterTrash: @escaping @Sendable () -> Void = {},
        admin: @escaping @Sendable ([String]) -> AdminRemovalResult = { _ in .cancelled }
    ) -> ReclaimEngine {
        let bin = root.appendingPathComponent("trashed")
        return ReclaimEngine(
            environment: environment,
            walker: walker,
            operationLog: nil,
            runningBundleIDsProvider: running,
            commandLinesProvider: commandLines,
            trashHandler: { [trashed] url in
                let destination = bin.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.update { $0.append(url.path) }
                afterTrash()
                return destination
            },
            adminRemover: { [adminCalls] paths in
                adminCalls.update { $0.append(paths) }
                return admin(paths)
            }
        )
    }
}

private func chmodPath(_ path: String, _ mode: mode_t) { _ = chmod(path, mode) }

@Suite("PathValidator letter case")
struct PathValidatorCaseTests {
    @Test("Protected folders and Apple's sync caches are refused however they are spelled")
    func refusesOtherSpellings() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let validator = PathValidator(environment: fixture.environment)

        for relative in ["com.apple.safari", "cloudkit/data.db", "COM.APPLE.BIRD/x"] {
            let path = try fixture.write(fixture.home("Library/Caches/\(relative)"))
            #expect(throws: PathValidationError.self, "\(relative)") { try validator.validate(path) }
        }
        // Folding only adds refusals: another spelling of an allowed folder is still out of scope.
        let allowed = try fixture.write(fixture.home("Library/Caches/com.example.app/data"))
        #expect(throws: Never.self) { try validator.validate(allowed) }
        #expect(throws: PathValidationError.self) {
            try validator.validate(fixture.home("library/caches/com.example.app/data"))
        }
    }

    @Test("Build folders reach into Documents only under its exact name")
    func projectOverrideIsExact() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.write(fixture.home("Documents/app/node_modules/index.js"))

        func validate(_ folder: String) throws -> ValidatedTarget {
            let path = fixture.home("\(folder)/app/node_modules")
            return try PathValidator(environment: fixture.environment)
                .addingProjectArtifactTargets([path], scanRoots: [fixture.home(folder)])
                .validate(path)
        }
        #expect(throws: Never.self) { try validate("Documents") }
        #expect(throws: PathValidationError.self) { try validate("documents") }
    }

    @Test("Sweepit's own bundle is refused in any letter case, Unicode form or through a link")
    func refusesOwnBundle() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let composed = fixture.home("Applications/Sw\u{00E9}epit.app")
        try fixture.write(composed + "/Contents/Info.plist")
        let link = fixture.root.appendingPathComponent("link.app").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: composed)

        for (target, own) in [
            (composed, composed),
            (fixture.home("Applications/SWE\u{0301}EPIT.app"), composed),
            (composed, link)
        ] {
            let validator = PathValidator.forAppOwnedTargets(
                [target], environment: fixture.environment, selfBundlePath: own
            )
            #expect(throws: PathValidationError.self, "\(target) \(own)") { try validator.validate(target) }
        }
    }

    @Test("A combining mark after a slash cannot hide a folder level")
    func refusesFusedSeparators() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let nested = fixture.home("Downloads/folder") + "/\u{0301}x.dmg"
        try fixture.write(nested)
        #expect(throws: PathValidationError.self) {
            try PathValidator(environment: fixture.environment).validate(nested)
        }
    }

    @Test("Only single runtime images inside CoreSimulator's Images folder are in scope")
    func imagesFolderScope() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let validator = PathValidator(environment: fixture.environment)
        for name in ["iOS.dmg", "images.plist", ".hidden", "Folder/inner.dmg"] { try fixture.write(fixture.image(name)) }

        #expect(throws: Never.self) { try validator.validate(fixture.image("iOS.dmg")) }
        #expect(throws: Never.self) { try validator.validate(fixture.image("Folder")) }
        for name in ["", "images.plist", "Images.PLIST", ".hidden", "Folder/inner.dmg"] {
            #expect(throws: PathValidationError.self, "\(name)") { try validator.validate(fixture.image(name)) }
        }
    }
}

@Suite("ReclaimEngine safety")
struct ReclaimSafetyTests {
    // MARK: Removal mode

    @Test("Anything in the Trash is deleted, never moved into the Trash again")
    func trashIsNeverTrashed() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let old = try fixture.write(fixture.home(".Trash/old.txt"))

        let summary = await fixture.engine().reclaim(items: [fixture.item([old], risk: .review)])
        #expect(summary.deletedCount == 1)
        #expect(fixture.trashed.value.isEmpty)
        #expect(!fixture.exists(old))
    }

    @Test("A home path that can't be changed fails visibly instead of asking for a password")
    func homePathsNeverUseAdmin() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let devices = fixture.home("Library/Developer/CoreSimulator/Devices")
        let file = try fixture.write(devices + "/A/data.bin")
        chmodPath(devices, 0o555)
        defer { chmodPath(devices, 0o755) }

        let summary = await fixture.engine().reclaim(
            items: [fixture.item([devices], risk: .review, requiresAdmin: true)]
        )
        #expect(fixture.adminCalls.value.isEmpty)
        #expect(summary.outcomes.map(\.disposition) == [.failed])
        #expect(fixture.exists(file))
    }

    // MARK: Checks right before the change

    @Test("A parent folder swapped for a link while measuring is caught before deleting")
    func revalidatesAfterMeasuring() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let vendor = fixture.home("Library/Caches/vendor")
        try fixture.write(vendor + "/app/sub/data")
        let outside = fixture.root.appendingPathComponent("outside").path
        let secret = try fixture.write(outside + "/app/secret.txt")

        // The walker asks about each folder it enters, which is a hook into the measurement.
        let swapped = Box(false)
        let walker = DirectoryWalker(isOnOtherVolume: { _, _, _ in
            if !swapped.value {
                swapped.value = true
                try? FileManager.default.moveItem(atPath: vendor, toPath: vendor + "-moved")
                try? FileManager.default.createSymbolicLink(atPath: vendor, withDestinationPath: outside)
            }
            return false
        })
        let summary = await fixture.engine(walker: walker).reclaim(items: [fixture.item([vendor + "/app"])])
        #expect(swapped.value)
        #expect(fixture.exists(secret))
        #expect(summary.outcomes.map(\.disposition) == [.failed])
    }

    @Test("A parent folder swapped for a link after the last check cannot redirect the deletion")
    func swapAfterValidation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let vendor = fixture.home("Library/Caches/vendor")
        try fixture.write(vendor + "/app/data")
        let outside = fixture.root.appendingPathComponent("outside").path
        let secret = try fixture.write(outside + "/app/secret.txt")

        // The folders above the target are checked for mounts after `PathValidator` has accepted it.
        let swapped = Box(false)
        var engine = fixture.engine()
        engine.mountPointCheck = { path in
            if path == vendor, !swapped.value {
                swapped.value = true
                try? FileManager.default.moveItem(atPath: vendor, toPath: vendor + "-moved")
                try? FileManager.default.createSymbolicLink(atPath: vendor, withDestinationPath: outside)
            }
            return false
        }
        let summary = await engine.reclaim(items: [fixture.item([vendor + "/app"])])
        #expect(swapped.value)
        #expect(fixture.exists(secret))
        #expect(summary.outcomes.map(\.disposition) == [.failed])
        #expect(summary.totalBytesFreed == 0)
    }

    @Test("A target swapped after the last check is refused and counts as nothing freed", arguments: [true, false])
    func targetSwapAfterValidation(replacedByLink: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let vendor = fixture.home("Library/Caches/vendor")
        try fixture.write(vendor + "/app/data")

        let swapped = Box(false)
        var engine = fixture.engine()
        engine.mountPointCheck = { path in
            if path == vendor, !swapped.value {
                swapped.value = true
                try? FileManager.default.moveItem(atPath: vendor + "/app", toPath: vendor + "/moved")
                if replacedByLink {
                    try? FileManager.default.createSymbolicLink(atPath: vendor + "/app", withDestinationPath: vendor + "/moved")
                }
            }
            return false
        }
        let summary = await engine.reclaim(items: [fixture.item([vendor + "/app"])])
        #expect(swapped.value)
        #expect(fixture.exists(vendor + "/moved/data"))
        #expect(summary.outcomes.map(\.disposition) == [replacedByLink ? .failed : .skipped])
        #expect(summary.totalBytesFreed == 0)
    }

    @Test("An opened folder stays the one that was checked, and links inside a tree are not followed")
    func removesThroughOpenFolders() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default
        let vendor = fixture.home("Library/Caches/vendor")
        let outside = fixture.root.appendingPathComponent("outside").path
        let secret = try fixture.write(outside + "/app/secret.txt")
        for name in ["app/a/b/c/data", "app/.hidden", "app/e\u{301}", "app/\u{1F9F9} x/y"] { try fixture.write(vendor + "/" + name) }
        try fm.createSymbolicLink(atPath: vendor + "/app/link", withDestinationPath: outside)
        try fm.createDirectory(atPath: vendor + "/app/unreadable", withIntermediateDirectories: true)
        chmodPath(vendor + "/app/unreadable", 0)

        let validator = PathValidator(environment: fixture.environment)
        let target = try validator.validate(vendor + "/app")
        let folder = try validator.openParentFolder(of: target)
        defer { close(folder) }
        try fm.moveItem(atPath: vendor, toPath: vendor + "-moved")
        try fm.createSymbolicLink(atPath: vendor, withDestinationPath: outside)

        try AnchoredRemoval.remove(target, in: folder)
        #expect(!fixture.exists(vendor + "-moved/app"))
        #expect(fixture.exists(secret))
        #expect(throws: PathValidationError.self) { try AnchoredRemoval.remove(target, in: folder) }
        #expect(throws: PathValidationError.self) { try validator.openParentFolder(of: target) }
    }

    @Test("A very deep tree is removed or fails cleanly, but never overflows the stack", arguments: [190, 400])
    func deepTree(levels: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        // Terminals allow 256 open files, which the tests running at the same time share.
        var limit = rlimit()
        getrlimit(RLIMIT_NOFILE, &limit)
        limit.rlim_cur = max(limit.rlim_cur, min(limit.rlim_max, 10_240))
        setrlimit(RLIMIT_NOFILE, &limit)

        let path = fixture.home("Library/Caches/vendor/deep")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        var folder = open(path, O_RDONLY | O_DIRECTORY)
        for _ in 0..<levels {
            #expect(mkdirat(folder, "d", 0o755) == 0)
            let next = openat(folder, "d", O_RDONLY | O_DIRECTORY)
            close(folder)
            folder = next
        }
        close(folder)

        let validator = PathValidator(environment: fixture.environment)
        let target = try validator.validate(path)
        let parent = try validator.openParentFolder(of: target)
        defer { close(parent) }
        // Off the main thread, like a real clean, where the stack is smaller.
        let failure = await Task.detached { () -> (any Error)? in
            do { try AnchoredRemoval.remove(target, in: parent); return nil } catch { return error }
        }.value
        if levels < AnchoredRemoval.maxDepth {
            #expect(failure == nil)
            #expect(!fixture.exists(path))
        } else {
            guard case .tooDeep = failure as? AnchoredRemoval.Failure else {
                Issue.record("Expected tooDeep, got \(String(describing: failure))")
                return
            }
        }
    }

    @Test("A target replaced by a link or another type is refused")
    func refusesReplacedTarget() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let validator = PathValidator(environment: fixture.environment)
        let path = fixture.home("Library/Caches/vendor/app")
        try fixture.write(path + "/data")
        let target = try validator.validate(path)
        let folder = try validator.openParentFolder(of: target)
        defer { close(folder) }

        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: fixture.root.path)
        #expect(throws: PathValidationError.symlinkNotAllowed(path)) { try AnchoredRemoval.remove(target, in: folder) }
        try FileManager.default.removeItem(atPath: path)
        try fixture.write(path)
        #expect(throws: PathValidationError.self) { try AnchoredRemoval.remove(target, in: folder) }
        #expect(fixture.exists(path))
    }

    @Test("A folder with another volume mounted in it, or that is a mount point, is refused")
    func refusesOtherVolumes() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let app = fixture.home("Library/Caches/app")
        let file = try fixture.write(app + "/mounted/data")
        let derivedData = fixture.home("Library/Developer/Xcode/DerivedData")
        let build = try fixture.write(derivedData + "/Project/build.o")

        let walker = DirectoryWalker(isOnOtherVolume: { path, _, _ in path.hasSuffix("/mounted") })
        let inside = await fixture.engine(walker: walker).reclaim(items: [fixture.item([app])])
        #expect(inside.outcomes.map(\.disposition) == [.failed])
        #expect(inside.outcomes.first?.reason?.contains("another volume") == true)
        #expect(fixture.exists(file))

        var engine = fixture.engine()
        engine.mountPointCheck = { $0 == derivedData }
        let mountPoint = await engine.reclaim(items: [fixture.item([derivedData])])
        #expect(mountPoint.outcomes.map(\.disposition) == [.failed])
        #expect(fixture.exists(build))

        #expect(ReclaimEngine.isMountPoint("/dev"))
        #expect(!ReclaimEngine.isMountPoint(app))
    }

    @Test("An app opened during the run keeps its cache")
    func rechecksRunningApps() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try fixture.write(fixture.home("Library/Caches/first/data"))
        let second = try fixture.write(fixture.home("Library/Caches/com.example.second/data"))
        let opened = Box(false)

        var engine = fixture.engine(
            running: { opened.value ? ["com.example.second"] : [] },
            afterTrash: { opened.value = true }
        )
        engine.runningAppsMaxAge = .zero
        let summary = await engine.reclaim(items: [fixture.item([first, second], risk: .review, bundleIDs: [nil, "com.example.second"])])
        #expect(summary.outcomes.map(\.disposition) == [.trashed, .skipped])
        #expect(fixture.exists(second))
    }

    @Test("A process started during the run keeps its folder; one process listing serves many targets")
    func rechecksCommandLines() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        func targets(_ prefix: String) throws -> [String] {
            try (0..<4).map { try fixture.write(fixture.home("Library/Caches/\(prefix)\($0)/data")) }
        }
        let started = Box(false)
        let tools = try targets("tool")
        var engine = fixture.engine(
            commandLines: { started.value ? ["node \(tools[1])"] : [] },
            afterTrash: { started.value = true }
        )
        engine.commandLinesMaxAge = .zero
        let summary = await engine.reclaim(items: [fixture.item(tools, risk: .review)])
        #expect(summary.outcomes.map(\.disposition) == [.trashed, .skipped, .trashed, .trashed])

        let reads = Box(0)
        var throttled = fixture.engine(commandLines: { reads.update { $0 += 1 }; return [] })
        throttled.commandLinesMaxAge = .seconds(600)
        _ = await throttled.reclaim(items: [fixture.item(try targets("other"))])
        #expect(reads.value == 1)
    }

    @Test("A log written to since the scan is kept")
    func keepsFreshLogs() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let old = try fixture.write(
            fixture.home("Library/Logs/old.log"), modifiedAt: Date().addingTimeInterval(-10 * 86_400)
        )
        let fresh = try fixture.write(fixture.home("Library/Logs/fresh.log"))

        let summary = await fixture.engine().reclaim(items: [fixture.item([old, fresh], id: "user-logs")])
        #expect(summary.outcomes.map(\.disposition) == [.deleted, .skipped])
        #expect(fixture.exists(fresh))
    }

    // MARK: Honest results

    @Test("Entries of a container that could not be removed count as a failure")
    func reportsContainerFailures() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let trash = fixture.home(".Trash")
        try fixture.write(trash + "/file.txt")
        try FileManager.default.createSymbolicLink(atPath: trash + "/link", withDestinationPath: "/nowhere")

        let summary = await fixture.engine().reclaim(items: [fixture.item([trash], id: ScanItem.trashItemID)])
        #expect(summary.outcomes.map(\.disposition) == [.deleted, .failed])
        #expect(summary.outcomes.last?.reason?.hasPrefix("1 item could not be removed: ") == true)
        #expect(summary.totalBytesFreed == 16_384)
    }

    @Test("Stopping before the first entry of a full container is not 'Already empty'")
    func stoppedContainerIsCancelled() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let derivedData = fixture.home("Library/Developer/Xcode/DerivedData")
        let file = try fixture.write(derivedData + "/Project/build.o")

        let engine = fixture.engine(commandLines: { withUnsafeCurrentTask { $0?.cancel() }; return [] })
        let summary = await Task { await engine.reclaim(items: [fixture.item([derivedData])]) }.value
        #expect(summary.outcomes.map(\.reason) == ["Cancelled"])
        #expect(fixture.exists(file))
    }

    @Test("A folder deleted only in part reports what is gone and the failure")
    func reportsPartlyDeletedFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let app = fixture.home("Library/Caches/app")
        for index in 0..<40 { try fixture.write(app + "/file\(index)") }
        try fixture.write(app + "/locked/data")
        chmodPath(app + "/locked", 0o555)
        defer { chmodPath(app + "/locked", 0o755) }

        let before = try DirectoryWalker().measure(at: app).allocatedBytes
        let summary = await fixture.engine().reclaim(items: [fixture.item([app])])
        let after = try DirectoryWalker().measure(at: app).allocatedBytes
        #expect(after < before)
        #expect(summary.outcomes.map(\.disposition) == [.deleted, .failed])
        #expect(summary.totalBytesFreed == before - after)
    }

    @Test("Hard-linked files count as freed only when their last link goes")
    func hardLinksCountOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default
        let store = fixture.home("Library/pnpm/store")
        try fixture.write(store + "/a/shared")
        try fm.createDirectory(atPath: store + "/b", withIntermediateDirectories: true)
        try fm.linkItem(atPath: store + "/a/shared", toPath: store + "/b/shared")
        try fixture.write(store + "/c/used")
        try fm.linkItem(atPath: store + "/c/used", toPath: fixture.root.appendingPathComponent("outside/used").path)

        let summary = await fixture.engine().reclaim(items: [fixture.item([store])])
        #expect(summary.outcomes.map(\.disposition) == [.deleted])
        #expect(summary.totalBytesFreed == 16_384)
    }

    @Test("A volume mounted part-way down to the target is refused")
    func refusesMountsAboveTheTarget() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let google = fixture.home("Library/Caches/Google")
        let file = try fixture.write(google + "/Earth/a")

        var engine = fixture.engine()
        engine.mountPointCheck = { $0 == google }
        let summary = await engine.reclaim(items: [fixture.item([google + "/Earth"])])
        #expect(summary.outcomes.map(\.disposition) == [.failed])
        #expect(fixture.exists(file))
    }

    @Test("A project worked on since the scan keeps its build folders", arguments: ["app/main.js", "other/new.js"])
    func skipsProjectsActiveAgain(changedFile: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let old = Date().addingTimeInterval(-40 * 86_400)
        let repository = fixture.home("Projects/repo")
        try fixture.write(repository + "/.git/HEAD", modifiedAt: old)
        try fixture.write(repository + "/app/main.js", modifiedAt: old)
        try fixture.write(repository + "/app/node_modules/p/i.js", modifiedAt: old)
        let quiet = fixture.home("Projects/quiet")
        try fixture.write(quiet + "/main.js", modifiedAt: old)
        try fixture.write(quiet + "/node_modules/p/i.js", modifiedAt: old)
        let items = try await ProjectArtifactsProbe().run(walker: DirectoryWalker(), environment: fixture.environment)
        #expect(items.flatMap(\.children).count == 2)

        try fixture.write(repository + "/" + changedFile)
        let engine = fixture.engine().allowingTargets(of: items, projectFolders: [])
        let summary = await engine.reclaim(items: items)
        #expect(fixture.exists(repository + "/app/node_modules/p/i.js"))
        #expect(!fixture.exists(quiet + "/node_modules"))
        #expect(summary.trashedCount == 1 && summary.skippedCount == 1)
        #expect(summary.outcomes.contains { $0.reason == "Skipped because it changed since the scan" })
    }

    @Test("Moving hard-linked files to the Trash logs the size the dialog showed, and so does the Trash itself")
    func trashedBytesMatchTheScan() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let linked = try fixture.write(fixture.home("Library/pnpm/store/v10/linked"), bytes: 1_000_000)
        try fixture.write(fixture.home("Library/pnpm/store/v10/free"), bytes: 100_000)
        try FileManager.default.linkItem(atPath: linked, toPath: fixture.root.appendingPathComponent("outside/linked").path)
        let probe = try #require(BuiltInProbes.all().first { $0.id == "pnpm-store" })
        let items = try await probe.run(walker: DirectoryWalker(), environment: fixture.environment)

        let summary = await fixture.engine().reclaim(items: items)
        #expect(summary.trashedCount == 1)
        #expect(summary.bytesMovedToTrash == items.first?.bytes)

        let inTrash = try fixture.write(fixture.home(".Trash/linked"), bytes: 1_000_000)
        try FileManager.default.linkItem(atPath: inTrash, toPath: fixture.root.appendingPathComponent("outside/other").path)
        let free = try fixture.write(fixture.home(".Trash/free"))
        let trash = try await TrashProbe().run(walker: DirectoryWalker(), environment: fixture.environment)
        #expect(trash.first?.bytes == (try DirectoryWalker().measure(at: free).allocatedBytes))
    }

    @Test("The live clock keeps running between scans and stands still during one")
    func liveClock() async throws {
        let live = ProbeEnvironment.live()
        let scan = live.startingScan()
        let (liveStart, scanStart) = (live.now, scan.now)
        try await Task.sleep(for: .milliseconds(20))
        #expect(live.now > liveStart)
        #expect(scan.now == scanStart)
    }

    // MARK: Admin removal

    @Test("Admin items share one password prompt and are reported by what is really gone")
    func batchesAdminRemovals() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let images = try ["A.dmg", "B.dmg"].map { try fixture.write(fixture.image($0)) }
        let registry = try fixture.write(fixture.image("images.plist"))
        let empty = fixture.image("Empty")
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)

        let engine = fixture.engine(admin: { paths in
            try? FileManager.default.removeItem(atPath: paths[0])
            return .failed("Resource busy")
        })
        let summary = await engine.reclaim(items: [
            fixture.item([images[0], registry, empty], id: "one", risk: .review, requiresAdmin: true),
            fixture.item([images[1]], id: "two", risk: .review, requiresAdmin: true)
        ])
        #expect(fixture.adminCalls.value == [images])
        let results = Dictionary(grouping: summary.outcomes, by: \.path).mapValues { $0.map(\.disposition) }
        #expect(results == [images[0]: [.deleted], images[1]: [.failed], registry: [.failed], empty: [.failed]])
        #expect(summary.totalBytesFreed == 16_384)
    }

    @Test("An image folder that can't be fully read is never handed to the admin remover")
    func refusesUnreadableAdminTargets() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let folder = fixture.image("Runtime")
        try fixture.write(folder + "/image.dmg")
        try fixture.write(folder + "/private/data")
        chmodPath(folder + "/private", 0)
        defer { chmodPath(folder + "/private", 0o755) }

        let summary = await fixture.engine().reclaim(
            items: [fixture.item([folder], risk: .review, requiresAdmin: true)]
        )
        #expect(fixture.adminCalls.value.isEmpty)
        #expect(summary.outcomes.map(\.disposition) == [.failed])
    }

    @Test("The admin command enters each folder, checks it is the real one, and stops at the first failure")
    func adminCommand() {
        #expect(ReclaimEngine.adminShellCommand(for: ["/x y/a b", "/it's"])
            == "cd '/x y' && [ \"$(/bin/pwd -P)\" = '/x y' ] && /bin/rm -rfx -- './a b'"
            + " && cd '/' && [ \"$(/bin/pwd -P)\" = '/' ] && /bin/rm -rfx -- './it'\\''s'")
    }

    @Test("The admin command removes its targets, but nothing once their folder was swapped for a link", arguments: [
        (false, false), (true, false), (true, true)
    ])
    func adminCommandRuns(swapped: Bool, beforeBuilding: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        // The temporary folder itself is behind a link, which the command refuses as well.
        let folder = try #require(PathValidator.resolveRealPath(fixture.root.path)) + "/it's images"
        let outside = fixture.root.appendingPathComponent("outside").path
        try fixture.write(folder + "/-a b/data")
        try fixture.write(folder + "/kept")
        let secret = try fixture.write(outside + "/-a b/data")
        var command = ReclaimEngine.adminShellCommand(for: [folder + "/-a b"])
        if swapped {
            try FileManager.default.moveItem(atPath: folder, toPath: folder + "-moved")
            try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: outside)
        }

        if beforeBuilding { command = ReclaimEngine.adminShellCommand(for: [folder + "/-a b"]) }

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", command]
        try shell.run()
        shell.waitUntilExit()
        #expect((shell.terminationStatus == 0) == !swapped)
        #expect(fixture.exists(folder + "/-a b") == swapped)
        #expect(fixture.exists(secret))
        #expect(fixture.exists(folder + (swapped ? "-moved" : "") + "/kept"))
    }
}
