import Foundation
import Testing
@testable import SweepitCore

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct TempFixture {
    let root: URL
    let home: URL
    let systemRoot: URL
    let fakeTrash: URL
    let outside: URL
    let logFile: URL

    init() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("sweepit-reclaim-\(UUID().uuidString)")
        self.root = base
        self.home = base.appendingPathComponent("home")
        self.systemRoot = base.appendingPathComponent("sysroot")
        self.fakeTrash = base.appendingPathComponent("simulated-trash")
        self.outside = base.appendingPathComponent("outside-sensitive")
        self.logFile = base.appendingPathComponent("logs/operations.jsonl")

        for dir in [home, systemRoot, fakeTrash, outside] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func environment(now: Date = Date()) -> ProbeEnvironment {
        ProbeEnvironment(
            homeDirectory: home.path,
            systemRoot: systemRoot.path,
            now: now,
            minimumReportedBytes: 1,
            localSnapshotLister: { [] }
        )
    }

    @discardableResult
    func writeHome(_ relative: String, bytes: Int = 8192, modifiedAt date: Date? = nil) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try writeFile(at: url, bytes: bytes, modifiedAt: date)
        return url
    }

    @discardableResult
    func writeSystem(_ relative: String, bytes: Int = 8192, modifiedAt date: Date? = nil) throws -> URL {
        let url = systemRoot.appendingPathComponent(relative)
        try writeFile(at: url, bytes: bytes, modifiedAt: date)
        return url
    }

    func writeFile(at url: URL, bytes: Int = 8192, modifiedAt date: Date? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: bytes).write(to: url)
        if let date {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    /// Moves trashed items into an isolated temp folder so tests never touch the real `~/.Trash`.
    func isolatedTrashHandler(recording box: LockedBox<[String]>? = nil) -> ReclaimEngine.TrashHandler {
        let trashDir = fakeTrash
        return { url in
            let dest = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: dest)
            box?.withLock { $0.append(url.path) }
            return dest
        }
    }
}

@Suite("PathValidator")
struct PathValidatorTests {
    @Test("Rejects protected macOS roots, user roots, and protected Apple sync caches")
    func rejectsProtectedRoots() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let validator = PathValidator(environment: env)

        let protectedPaths = [
            "/",
            "/System",
            "/System/Library",
            "/Applications",
            "/Library",
            "/Volumes",
            "/Users",
            "/etc",
            "/private/etc",
            env.homeDirectory,
            env.homePath("Desktop"),
            env.homePath("Desktop/file.txt"),
            env.homePath("Documents"),
            env.homePath("Documents/report.pdf"),
            env.homePath("Downloads"),
            env.homePath("Pictures"),
            env.homePath("Library"),
            env.homePath("Library/Application Support"),
            env.homePath("Library/Caches"),
            env.homePath("Library/Caches/CloudKit"),
            env.homePath("Library/Caches/CloudKit/data.db"),
            env.homePath("Library/Caches/com.apple.Safari"),
            env.homePath("Library/Caches/com.apple.bird"),
            env.homePath("Library/Caches/com.apple.nsurlsessiond")
        ]

        for path in protectedPaths {
            #expect(throws: PathValidationError.self) {
                try validator.validate(path)
            }
            do {
                _ = try validator.validate(path)
                Issue.record("Expected protectedPath rejection for \(path)")
            } catch PathValidationError.protectedPath {
                // Expected.
            } catch {
                Issue.record("Expected protectedPath for \(path), got \(error)")
            }
        }
    }

    @Test("Rejects '..' and '.' traversal segments before standardization")
    func rejectsTraversal() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let validator = PathValidator(environment: env)
        try fixture.writeHome("Documents/secret.txt")
        try fixture.writeHome("Library/Caches/Homebrew/bottle.tar")

        let traversalPaths = [
            env.homePath("Library/Caches") + "/../../Documents/secret.txt",
            env.homePath("Library/Caches/Homebrew") + "/../CloudKit",
            env.homePath("Library/Caches/Homebrew") + "/./bottle.tar",
            env.homePath("Library/Caches/Homebrew") + "/evil\nline",
            "relative/path/cache"
        ]

        for path in traversalPaths {
            do {
                _ = try validator.validate(path)
                Issue.record("Expected rejection for \(path)")
            } catch PathValidationError.traversalNotAllowed, PathValidationError.emptyOrRelativePath {
                // Expected.
            } catch {
                Issue.record("Unexpected error for \(path): \(error)")
            }
        }
    }

    @Test("Rejects direct symlinks and symlinked parent components attempting scope escape")
    func rejectsSymlinksAndParentSymlinkEscapes() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let validator = PathValidator(environment: env)
        let fm = FileManager.default

        let sensitiveFile = fixture.outside.appendingPathComponent("secret.txt")
        try fixture.writeFile(at: sensitiveFile, bytes: 4096)

        let cachesDir = fixture.home.appendingPathComponent("Library/Caches")
        try fm.createDirectory(at: cachesDir, withIntermediateDirectories: true)

        // Direct symlink to file inside ~/Library/Caches
        let directLink = cachesDir.appendingPathComponent("com.evil.link")
        try fm.createSymbolicLink(at: directLink, withDestinationURL: sensitiveFile)

        do {
            _ = try validator.validate(directLink.path)
            Issue.record("Expected symlinkNotAllowed for direct symlink")
        } catch PathValidationError.symlinkNotAllowed {
            // Expected.
        }

        // Symlinked parent folder inside ~/Library/Caches pointing outside
        let parentLink = cachesDir.appendingPathComponent("com.evil.dirlink")
        try fm.createSymbolicLink(at: parentLink, withDestinationURL: fixture.outside)

        let escapedTarget = parentLink.appendingPathComponent("secret.txt").path
        do {
            _ = try validator.validate(escapedTarget)
            Issue.record("Expected symlinkInParentPath for escaped target")
        } catch PathValidationError.symlinkInParentPath {
            // Expected.
        }

        // Ensure the outside target file was untouched.
        #expect(fm.fileExists(atPath: sensitiveFile.path))
    }

    @Test("Rejects out-of-scope paths and non-installer files in Downloads")
    func rejectsOutOfScopePaths() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let validator = PathValidator(environment: env)

        let projectFile = try fixture.writeHome("Projects/app/main.swift")
        let pdfInDownloads = try fixture.writeHome("Downloads/invoice.pdf")
        let nestedDmg = try fixture.writeHome("Downloads/subfolder/nested.dmg")
        let validDmg = try fixture.writeHome("Downloads/App.dmg")

        for disallowed in [projectFile.path, pdfInDownloads.path, nestedDmg.path] {
            do {
                _ = try validator.validate(disallowed)
                Issue.record("Expected outOfAllowedScope for \(disallowed)")
            } catch PathValidationError.outOfAllowedScope {
                // Expected.
            }
        }

        let validated = try validator.validate(validDmg.path, expectedKind: .file)
        #expect(validated.kind == .file)
        #expect(validated.preserveContainer == false)
    }

    @Test("Detects vanished items and items whose type changed between scan and delete")
    func detectsVanishedAndChangedTypeItems() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let validator = PathValidator(environment: env)
        let fm = FileManager.default

        let missingPath = env.homePath("Library/Caches/com.example.vanished")
        do {
            _ = try validator.validate(missingPath)
            Issue.record("Expected itemNotFound")
        } catch PathValidationError.itemNotFound {
            // Expected.
        }

        // Create a directory where a regular file was expected (e.g., old log replaced by directory).
        let swappedPath = fixture.home.appendingPathComponent("Library/Logs/old.log")
        try fm.createDirectory(at: swappedPath, withIntermediateDirectories: true)

        do {
            _ = try validator.validate(swappedPath.path, expectedKind: .file)
            Issue.record("Expected unexpectedFileType")
        } catch PathValidationError.unexpectedFileType(_, let expected, let actual) {
            #expect(expected == .file)
            #expect(actual == "directory")
        }
    }
}

@Suite("ReclaimEngine")
struct ReclaimEngineTests {
    @Test("Preserves container folders while clearing contents and keeps fresh logs intact")
    func preservesContainersWhileClearingSafeItems() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let fm = FileManager.default

        // Safe container fixtures
        let derivedFile = try fixture.writeHome("Library/Developer/Xcode/DerivedData/MyApp/build.o", bytes: 16_384, modifiedAt: tenDaysAgo)
        let brewFile = try fixture.writeHome("Library/Caches/Homebrew/wget.bottle.tar.gz", bytes: 8_192, modifiedAt: now)
        let trashFile = try fixture.writeHome(".Trash/old-screenshot.png", bytes: 8_192, modifiedAt: now)
        let oldLog = try fixture.writeHome("Library/Logs/old.log", bytes: 4_096, modifiedAt: tenDaysAgo)
        let freshLog = try fixture.writeHome("Library/Logs/today.log", bytes: 16_384, modifiedAt: now)

        let env = fixture.environment(now: now)
        let scanEngine = ScanEngine(probes: BuiltInProbes.all(), walker: DirectoryWalker(), environment: env)
        let snapshot = await scanEngine.scan()
        // The Trash is Review, but it is emptied for good like the Safe items, even with `trashReviewItems` on.
        let permanentItems = snapshot.items(for: .safe) + snapshot.items.filter(\.isTrash)
        #expect(permanentItems.count == 4)

        let trashedPaths = LockedBox<[String]>([])
        let logStore = OperationLogStore(fileURL: fixture.logFile)
        let reclaimEngine = ReclaimEngine(
            environment: env,
            operationLog: logStore,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler(recording: trashedPaths)
        )

        let summary = await reclaimEngine.reclaim(
            items: permanentItems,
            options: ReclaimOptions(trashReviewItems: true, skipRunningApps: true)
        )

        #expect(summary.totalBytesFreed > 0)
        #expect(summary.failedCount == 0)
        #expect(summary.trashedCount == 0) // Deleted directly, never trashed
        #expect(trashedPaths.withLock { $0.isEmpty })

        // Contents removed
        #expect(!fm.fileExists(atPath: derivedFile.path))
        #expect(!fm.fileExists(atPath: brewFile.path))
        #expect(!fm.fileExists(atPath: trashFile.path))
        #expect(!fm.fileExists(atPath: oldLog.path))

        // Container directories preserved
        #expect(fm.fileExists(atPath: env.homePath("Library/Developer/Xcode/DerivedData")))
        #expect(fm.fileExists(atPath: env.homePath("Library/Caches/Homebrew")))
        #expect(fm.fileExists(atPath: env.homePath(".Trash")))
        #expect(fm.fileExists(atPath: env.homePath("Library/Logs")))

        // Fresh log untouched
        #expect(fm.fileExists(atPath: freshLog.path))

        // Operation log recorded the run
        let logged = try logStore.loadRecent()
        #expect(logged.count == 1)
        #expect(logged[0].totalBytesFreed == summary.totalBytesFreed)
    }

    @Test("Routes review items to Trash when trashReviewItems is true, and deletes directly when false")
    func trashVsDirectRemovalForReviewItems() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let now = Date()
        let fm = FileManager.default
        let env = fixture.environment(now: now)

        // 1) trashReviewItems = true
        let dmg1 = try fixture.writeHome("Downloads/AppOne.dmg", bytes: 16_384, modifiedAt: now)
        let backup1 = try fixture.writeHome("Library/Application Support/MobileSync/Backup/deviceA/Manifest.db", bytes: 16_384, modifiedAt: now)

        let scan1 = await ScanEngine(probes: [DownloadsInstallersProbe(), IOSBackupsProbe()], environment: env).scan()
        let trashedRecorder = LockedBox<[String]>([])
        let engine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler(recording: trashedRecorder)
        )

        let trashSummary = await engine.reclaim(
            items: scan1.items,
            options: ReclaimOptions(trashReviewItems: true)
        )

        #expect(trashSummary.trashedCount == 2)
        #expect(trashSummary.deletedCount == 0)
        #expect(trashSummary.totalBytesFreed > 0)
        #expect(!fm.fileExists(atPath: dmg1.path))
        #expect(!fm.fileExists(atPath: backup1.path))
        // Both Downloads and MobileSync/Backup containers preserved
        #expect(fm.fileExists(atPath: env.homePath("Downloads")))
        #expect(fm.fileExists(atPath: env.homePath("Library/Application Support/MobileSync/Backup")))
        #expect(trashedRecorder.withLock { $0.count == 2 })

        // 2) trashReviewItems = false -> direct delete, trashHandler not called
        let dmg2 = try fixture.writeHome("Downloads/AppTwo.dmg", bytes: 16_384, modifiedAt: now)
        let scan2 = await ScanEngine(probes: [DownloadsInstallersProbe()], environment: env).scan()
        let secondTrashRecorder = LockedBox<[String]>([])
        let directEngine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler(recording: secondTrashRecorder)
        )

        let deleteSummary = await directEngine.reclaim(
            items: scan2.items,
            options: ReclaimOptions(trashReviewItems: false)
        )

        #expect(deleteSummary.deletedCount == 1)
        #expect(deleteSummary.trashedCount == 0)
        #expect(!fm.fileExists(atPath: dmg2.path))
        #expect(secondTrashRecorder.withLock { $0.isEmpty })
    }

    @Test("Skips running app caches while cleaning non-running caches")
    func skipsRunningAppCaches() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let now = Date()
        let fm = FileManager.default
        let env = fixture.environment(now: now)

        let chromeCache = try fixture.writeHome("Library/Caches/Google/Chrome/cache_data", bytes: 16_384, modifiedAt: now)
        let vscodeCache = try fixture.writeHome("Library/Caches/com.microsoft.VSCode.ShipIt/update.zip", bytes: 16_384, modifiedAt: now)
        let idleCache = try fixture.writeHome("Library/Caches/ms-playwright/chromium.bin", bytes: 16_384, modifiedAt: now)
        let brewCache = try fixture.writeHome("Library/Caches/Homebrew/git.bottle.tar.gz", bytes: 16_384, modifiedAt: now)

        let snapshot = await ScanEngine(probes: BuiltInProbes.all(), environment: env).scan()
        let runningIDs: Set<String> = ["com.google.Chrome", "com.microsoft.VSCode"]

        let detector = RunningAppDetector()
        let conflicts = detector.detectConflicts(for: snapshot.items, runningBundleIDs: runningIDs)
        #expect(conflicts.count == 2)

        let reclaimEngine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { runningIDs },
            trashHandler: fixture.isolatedTrashHandler()
        )

        let summary = await reclaimEngine.reclaim(
            items: snapshot.items,
            options: ReclaimOptions(trashReviewItems: true, skipRunningApps: true)
        )

        #expect(summary.skippedCount == 2)
        #expect(summary.deletedCount == 1) // Homebrew
        #expect(summary.trashedCount == 1) // ms-playwright is a large download, so Review
        #expect(summary.failedCount == 0)

        // Running apps' caches remain untouched
        #expect(fm.fileExists(atPath: chromeCache.path))
        #expect(fm.fileExists(atPath: vscodeCache.path))

        // Idle caches were cleaned
        #expect(!fm.fileExists(atPath: idleCache.path))
        #expect(!fm.fileExists(atPath: brewCache.path))
    }

    @Test("Handles vanished items, changed-type items, and manual items safely")
    func handlesDisappearedChangedTypeAndManualItems() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let fm = FileManager.default
        let env = fixture.environment(now: now)

        let vanishedDmg = try fixture.writeHome("Downloads/Vanished.dmg", bytes: 8_192, modifiedAt: now)
        let oldLog = try fixture.writeHome("Library/Logs/swapped.log", bytes: 8_192, modifiedAt: tenDaysAgo)

        let snapshot = await ScanEngine(
            probes: [DownloadsInstallersProbe(), OldUserLogsProbe()],
            environment: env
        ).scan()

        // Mutate disk between scan and reclaim:
        // 1) Vanished.dmg disappears
        try fm.removeItem(at: vanishedDmg)
        // 2) swapped.log changes from file to directory
        try fm.removeItem(at: oldLog)
        try fm.createDirectory(at: oldLog, withIntermediateDirectories: true)

        let manualItem = ScanItem(
            id: "local-snapshots",
            title: "Local snapshots",
            subtitle: "1 snapshot",
            risk: .manual,
            category: .system,
            bytes: 0,
            itemCount: 1,
            targetPaths: ["/"],
            iconHint: .timeMachine
        )

        let engine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler()
        )

        let summary = await engine.reclaim(items: snapshot.items + [manualItem])

        #expect(summary.totalBytesFreed == 0)
        #expect(summary.deletedCount == 0)
        #expect(summary.trashedCount == 0)

        let byPath = Dictionary(uniqueKeysWithValues: summary.outcomes.map { ($0.path, $0) })
        #expect(byPath[vanishedDmg.path]?.disposition == .skipped)
        #expect(byPath[oldLog.path]?.disposition == .failed)
        #expect(byPath["/"]?.disposition == .skipped)
        // Swapped directory was NOT deleted
        #expect(fm.fileExists(atPath: oldLog.path))
    }

    @Test("Handles requiresAdmin cancellation gracefully while still processing user-owned paths")
    func handlesAdminCancellationAndSuccess() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let now = Date()
        let fm = FileManager.default
        let env = fixture.environment(now: now)

        let sysImage = try fixture.writeSystem("Library/Developer/CoreSimulator/Images/iOS18.dmg", bytes: 32_768, modifiedAt: now)
        let userDevice = try fixture.writeHome("Library/Developer/CoreSimulator/Devices/UUID-1/data.bin", bytes: 16_384, modifiedAt: now)

        // Single image files, never the Images folder itself.
        let simulators = ScanItem(
            id: "simulator-runtimes",
            title: "Simulator runtimes",
            subtitle: "",
            risk: .review,
            category: .developer,
            bytes: 49_152,
            itemCount: 2,
            targetPaths: [sysImage.path, env.homePath("Library/Developer/CoreSimulator/Devices")],
            iconHint: .xcode,
            requiresAdmin: true
        )

        // 1) User cancels admin authorization -> system images skipped cleanly, user devices still trashed!
        let cancelledEngine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler(),
            adminRemover: { _ in .cancelled }
        )

        let cancelSummary = await cancelledEngine.reclaim(
            items: [simulators],
            options: ReclaimOptions(trashReviewItems: true)
        )

        #expect(cancelSummary.trashedCount == 1)
        #expect(cancelSummary.skippedCount == 1)
        #expect(cancelSummary.failedCount == 0)
        #expect(!fm.fileExists(atPath: userDevice.path))
        #expect(fm.fileExists(atPath: sysImage.path))

        let skippedOutcome = try #require(cancelSummary.outcomes.first { $0.disposition == .skipped })
        #expect(skippedOutcome.reason?.localizedCaseInsensitiveContains("cancelled") == true)

        // 2) Admin authorization succeeds -> validated paths passed to adminRemover and bytes counted
        let adminReceivedPaths = LockedBox<[String]>([])
        let approvedEngine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler(),
            adminRemover: { paths in
                adminReceivedPaths.withLock { $0.append(contentsOf: paths) }
                for path in paths {
                    try? FileManager.default.removeItem(atPath: path)
                }
                return .succeeded
            }
        )

        let approvedSummary = await approvedEngine.reclaim(items: [simulators])

        #expect(approvedSummary.deletedCount == 1)
        #expect(approvedSummary.totalBytesFreed > 0)
        #expect(!fm.fileExists(atPath: sysImage.path))
        #expect(adminReceivedPaths.withLock { $0 == [PathValidator.normalize(sysImage.path)] })
    }

    @Test("Refuses to follow or delete symlinked escape targets passed to ReclaimEngine")
    func refusesSymlinkTargetsThroughEngine() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let fm = FileManager.default
        let env = fixture.environment()

        let outsideSecret = fixture.outside.appendingPathComponent("important.txt")
        try fixture.writeFile(at: outsideSecret, bytes: 4_096)

        let cachesDir = fixture.home.appendingPathComponent("Library/Caches")
        try fm.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        let evilLink = cachesDir.appendingPathComponent("com.evil.escape")
        try fm.createSymbolicLink(at: evilLink, withDestinationURL: fixture.outside)

        let maliciousItem = ScanItem(
            id: "evil-cache",
            title: "Evil cache",
            subtitle: "Should be blocked",
            risk: .safe,
            category: .caches,
            bytes: 4_096,
            itemCount: 1,
            targetPaths: [
                evilLink.path,
                evilLink.appendingPathComponent("important.txt").path,
                env.homePath("Documents")
            ],
            iconHint: .cache
        )

        let engine = ReclaimEngine(
            environment: env,
            operationLog: nil,
            runningBundleIDsProvider: { [] },
            trashHandler: fixture.isolatedTrashHandler()
        )

        let summary = await engine.reclaim(items: [maliciousItem])

        #expect(summary.totalBytesFreed == 0)
        #expect(summary.deletedCount == 0)
        #expect(summary.trashedCount == 0)
        #expect(summary.failedCount == 3)
        #expect(fm.fileExists(atPath: outsideSecret.path))
    }

    /// A trash handler that moves the entry, then cancels the run, exactly as if the user pressed
    /// Stop while that entry was being removed.
    private func cancellingTrashHandler(_ fixture: TempFixture) -> ReclaimEngine.TrashHandler {
        let moveToTrash = fixture.isolatedTrashHandler()
        return { url in
            let destination = try moveToTrash(url)
            withUnsafeCurrentTask { $0?.cancel() }
            return destination
        }
    }

    @Test("Cancelling mid-run keeps the remaining targets, counts what was removed, and logs the run")
    func cancellingMidRunSkipsRemainingTargets() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let fm = FileManager.default
        let first = try fixture.writeHome("Downloads/First.dmg", bytes: 16_384)
        let second = try fixture.writeHome("Downloads/Second.dmg", bytes: 16_384)
        let brewFile = try fixture.writeHome("Library/Caches/Homebrew/wget.bottle.tar.gz")

        let installers = ScanItem(
            id: "downloads-installers",
            title: "Installers",
            subtitle: "2 files",
            risk: .review,
            category: .downloads,
            bytes: 32_768,
            itemCount: 2,
            targetPaths: [first.path, second.path],
            children: [first, second].map {
                ScanChildItem(id: $0.path, title: $0.lastPathComponent, path: $0.path, bytes: 16_384)
            },
            iconHint: .installer
        )
        let homebrew = ScanItem(
            id: "homebrew-cache",
            title: "Homebrew downloads",
            subtitle: "1 file",
            risk: .safe,
            category: .caches,
            bytes: 8_192,
            itemCount: 1,
            targetPaths: [brewFile.deletingLastPathComponent().path],
            iconHint: .cache
        )

        let logStore = OperationLogStore(fileURL: fixture.logFile)
        let engine = ReclaimEngine(
            environment: fixture.environment(),
            operationLog: logStore,
            trashHandler: cancellingTrashHandler(fixture)
        )

        // A separate task, so the cancellation does not reach the test itself.
        let summary = await Task { await engine.reclaim(items: [installers, homebrew]) }.value

        // What was removed before the cancel stays removed and is counted.
        #expect(!fm.fileExists(atPath: first.path))
        #expect(summary.trashedCount == 1)
        #expect(summary.outcomes.first?.disposition == .trashed)
        #expect(summary.totalBytesFreed >= 16_384)
        #expect(summary.totalBytesFreed == summary.outcomes.first?.bytesFreed)

        // Everything after it is untouched and reported as cancelled.
        #expect(fm.fileExists(atPath: second.path))
        #expect(fm.fileExists(atPath: brewFile.path))
        #expect(summary.outcomes.count == 3)
        for outcome in summary.outcomes.dropFirst() {
            #expect(outcome.disposition == .skipped)
            #expect(outcome.reason == "Cancelled")
            #expect(outcome.bytesFreed == 0)
        }

        let logged = try logStore.loadRecent()
        #expect(logged.count == 1)
        #expect(logged.first?.id == summary.id)
        #expect(logged.first?.trashedCount == 1)
        #expect(logged.first?.outcomes.filter { $0.reason == "Cancelled" }.count == 2)
    }

    @Test("Cancelling inside a container keeps its remaining entries and counts only the removed one")
    func cancellingInsideContainerKeepsRemainingEntries() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let fm = FileManager.default
        let backupRoot = "Library/Application Support/MobileSync/Backup"
        for device in ["deviceA", "deviceB", "deviceC"] {
            try fixture.writeHome("\(backupRoot)/\(device)/Manifest.db", bytes: 16_384)
        }
        let container = fixture.home.appendingPathComponent(backupRoot).path
        let backups = ScanItem(
            id: "ios-backups",
            title: "iOS backups",
            subtitle: "3 backups",
            risk: .review,
            category: .system,
            bytes: 49_152,
            itemCount: 3,
            targetPaths: [container],
            iconHint: .backup
        )

        let logStore = OperationLogStore(fileURL: fixture.logFile)
        let engine = ReclaimEngine(
            environment: fixture.environment(),
            operationLog: logStore,
            trashHandler: cancellingTrashHandler(fixture)
        )
        let summary = await Task { await engine.reclaim(items: [backups]) }.value

        // Directory order is not defined, so check how many are left rather than which.
        #expect(try fm.contentsOfDirectory(atPath: container).count == 2)
        #expect(try fm.contentsOfDirectory(atPath: fixture.fakeTrash.path).count == 1)
        #expect(summary.trashedCount == 1)
        #expect((16_384..<32_768).contains(summary.totalBytesFreed))
        #expect(try logStore.loadRecent().first?.totalBytesFreed == summary.totalBytesFreed)
        // The two entries left behind show up as stopped.
        #expect(summary.outcomes.map(\.reason) == [nil, "Cancelled"])
    }

    @Test("Emptying the Trash in the same run never deletes items that run moved there")
    func emptiesTrashBeforeMovingItemsIntoIt() async throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        // Bigger than the Trash, so it comes first in the scan's size order.
        try fixture.writeHome("Downloads/Installer.dmg", bytes: 65_536)
        try fixture.writeHome(".Trash/old.txt", bytes: 4_096)
        let trash = fixture.home.appendingPathComponent(".Trash")
        let environment = fixture.environment()
        let items = await ScanEngine(probes: BuiltInProbes.all(), environment: environment).scan().items
            .sorted { $0.bytes > $1.bytes }
        #expect(items.map(\.id) == ["downloads-installers", "user-trash"])

        let engine = ReclaimEngine(
            environment: environment,
            operationLog: nil,
            trashHandler: { url in
                let destination = trash.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
        )
        let summary = await engine.reclaim(items: items)

        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["Installer.dmg"])
        #expect(summary.trashedCount == 1)
        #expect(summary.deletedCount == 1)
    }
}

@Suite("OperationLogStore")
struct OperationLogStoreTests {
    @Test("Round-trips multiple runs in newest-first order and ignores malformed lines")
    func roundTripsOperationLog() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let store = OperationLogStore(fileURL: fixture.logFile)
        #expect(try store.loadRecent().isEmpty)

        let t1 = Date(timeIntervalSince1970: 1_765_000_000)
        let t2 = Date(timeIntervalSince1970: 1_765_003_600)

        let run1 = ReclaimRunSummary(
            startedAt: t1,
            finishedAt: t1.addingTimeInterval(1.5),
            outcomes: [
                ReclaimTargetOutcome(
                    itemID: "homebrew-cache",
                    itemTitle: "Homebrew downloads",
                    path: "/tmp/example/Homebrew",
                    risk: .safe,
                    disposition: .deleted,
                    bytesFreed: 120_000
                )
            ]
        )

        let run2 = ReclaimRunSummary(
            startedAt: t2,
            finishedAt: t2.addingTimeInterval(2.2),
            outcomes: [
                ReclaimTargetOutcome(
                    itemID: "downloads-installers",
                    itemTitle: "App.dmg",
                    path: "/tmp/example/Downloads/App.dmg",
                    risk: .review,
                    disposition: .trashed,
                    bytesFreed: 500_000
                ),
                ReclaimTargetOutcome(
                    itemID: "chrome-cache",
                    itemTitle: "Chrome cache",
                    path: "/tmp/example/Chrome",
                    risk: .safe,
                    disposition: .skipped,
                    bytesFreed: 0,
                    reason: "Skipped because com.google.Chrome is currently running"
                )
            ]
        )

        try store.append(run1)
        // Inject a malformed line directly to verify resilience
        let handle = try FileHandle(forWritingTo: fixture.logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not-valid-json\n\n".utf8))
        try handle.close()

        try store.append(run2)

        // Reload via a brand new store instance
        let reloadedStore = OperationLogStore(fileURL: fixture.logFile)
        let loaded = try reloadedStore.loadRecent()

        #expect(loaded.count == 2)
        // Newest-first ordering
        #expect(loaded[0].id == run2.id)
        #expect(loaded[0].totalBytesFreed == 500_000)
        #expect(loaded[0].trashedCount == 1)
        #expect(loaded[0].skippedCount == 1)
        #expect(loaded[0].outcomes.count == 2)

        #expect(loaded[1].id == run1.id)
        #expect(loaded[1].totalBytesFreed == 120_000)
        #expect(loaded[1].deletedCount == 1)

        // Clear log
        try reloadedStore.clear()
        #expect(try reloadedStore.loadRecent().isEmpty)
    }

    @Test("Reading a few runs takes the last lines of the log, newest first, whatever their dates")
    func loadsOnlyTheLastRuns() throws {
        let fixture = try TempFixture()
        defer { fixture.cleanup() }

        let store = OperationLogStore(fileURL: fixture.logFile)
        // The clock was set back after the first run.
        let runs = [900.0, 100, 200].map {
            ReclaimRunSummary(
                startedAt: Date(timeIntervalSince1970: $0), finishedAt: Date(timeIntervalSince1970: $0), outcomes: []
            )
        }
        for run in runs { try store.append(run) }
        let handle = try FileHandle(forWritingTo: fixture.logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"cut off".utf8))
        try handle.close()

        #expect(try store.loadRecent(limit: 2).map(\.id) == [runs[2].id, runs[1].id])
        #expect(try store.loadRecent(limit: 0).map(\.id) == [runs[0].id, runs[2].id, runs[1].id])
        #expect(try store.loadRecent().count == 3)
    }

    @Test("Totals never count the same bytes as both freed and in the Trash")
    func totalsSeparateFreedFromTrash() {
        func run(_ time: TimeInterval, _ outcomes: [(String, ReclaimDisposition, Int64)]) -> ReclaimRunSummary {
            ReclaimRunSummary(
                startedAt: Date(timeIntervalSince1970: time),
                finishedAt: Date(timeIntervalSince1970: time),
                outcomes: outcomes.map {
                    ReclaimTargetOutcome(
                        itemID: $0.0, itemTitle: "", path: "/", risk: .review, disposition: $0.1, bytesFreed: $0.2
                    )
                }
            )
        }
        let trash = ScanItem.trashItemID
        let moved = run(1, [("a", .trashed, 500), ("b", .deleted, 30)])
        #expect(ReclaimTotals(runs: [moved]).bytesFreedNow == 30)
        #expect(ReclaimTotals(runs: [moved]).bytesStillInTrash == 500)

        // Newest first, as `loadRecent` returns them. The second run also trashes something new.
        let emptied = run(2, [(trash, .deleted, 500), ("c", .trashed, 70)])
        #expect(ReclaimTotals(runs: [emptied, moved]).bytesFreedNow == 530)
        #expect(ReclaimTotals(runs: [emptied, moved]).bytesStillInTrash == 70)

        // Only part of the Trash could be emptied.
        let partly = run(2, [(trash, .deleted, 200), (trash, .failed, 0)])
        #expect(ReclaimTotals(runs: [moved, partly]).bytesStillInTrash == 300)
    }
}
