import Foundation
import Testing
@testable import SweepitCore

@Suite("DirectoryWalker")
struct DirectoryWalkerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweepit-walk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(at url: URL, bytes: Int, modifiedAt date: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(repeating: 0x41, count: bytes)
        try data.write(to: url)
        if let date {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    @Test("Measures nested files without following symlinks")
    func skipsSymlinks() throws {
        let root = try makeTempDir()
        let outside = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        try writeFile(at: root.appendingPathComponent("a.bin"), bytes: 8192)
        try writeFile(at: outside.appendingPathComponent("big.bin"), bytes: 128_000)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link-out"),
            withDestinationURL: outside
        )

        let summary = try DirectoryWalker().measure(at: root.path)
        #expect(summary.itemCount == 1)
        #expect(summary.allocatedBytes >= 8192)
        #expect(summary.allocatedBytes < 65_536)
    }

    @Test("Deduplicates hard-linked files so pnpm-style stores are not double-counted")
    func deduplicatesHardLinks() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let original = root.appendingPathComponent("store/pkg.dat")
        let hardlink = root.appendingPathComponent("copy/pkg.dat")
        try writeFile(at: original, bytes: 16_384)
        try FileManager.default.createDirectory(at: hardlink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: hardlink)

        let single = try DirectoryWalker().measure(at: original.path)
        let both = try DirectoryWalker().measure(at: root.path)

        #expect(both.itemCount == 1)
        #expect(both.allocatedBytes == single.allocatedBytes)
    }

    @Test("Respects excludedPaths so overlapping probes never double-count")
    func respectsExclusions() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let keptDir = root.appendingPathComponent("OtherApp")
        let excludedDir = root.appendingPathComponent("Homebrew")
        try writeFile(at: keptDir.appendingPathComponent("cache.bin"), bytes: 8192)
        try writeFile(at: excludedDir.appendingPathComponent("bottle.tar"), bytes: 65_536)

        let excludedPath = (excludedDir.path as NSString).standardizingPath
        let summary = try DirectoryWalker().measure(at: root.path, excludedPaths: [excludedPath])

        #expect(summary.itemCount == 1)
        #expect(summary.allocatedBytes < 32_768)
    }

    @Test("Filters by modification date cutoff and file extension")
    func filtersByAgeAndExtension() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let oldDate = now.addingTimeInterval(-10 * 86_400)
        let freshDate = now.addingTimeInterval(-1 * 86_400)

        try writeFile(at: root.appendingPathComponent("old.log"), bytes: 4096, modifiedAt: oldDate)
        try writeFile(at: root.appendingPathComponent("fresh.log"), bytes: 4096, modifiedAt: freshDate)
        try writeFile(at: root.appendingPathComponent("app.dmg"), bytes: 8192, modifiedAt: freshDate)
        try writeFile(at: root.appendingPathComponent("notes.txt"), bytes: 8192, modifiedAt: oldDate)

        let cutoff = now.addingTimeInterval(-7 * 86_400)
        let oldLogs = try DirectoryWalker().measure(at: root.path, olderThan: cutoff, allowedExtensions: ["log"], collectMatchedPaths: true)
        #expect(oldLogs.itemCount == 1)
        #expect(oldLogs.matchedPaths.count == 1)
        #expect(oldLogs.matchedPaths[0].hasSuffix("old.log"))

        let installers = try DirectoryWalker().measure(at: root.path, maxDepth: 1, allowedExtensions: ["dmg", "pkg"], collectMatchedPaths: true)
        #expect(installers.itemCount == 1)
        #expect(installers.matchedPaths[0].hasSuffix("app.dmg"))
    }
}

@Suite("BuiltInProbes & ScanEngine")
struct ProbesAndScanEngineTests {
    private func makeFixtureHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweepit-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ root: URL, _ relative: String, bytes: Int, modifiedAt date: Date? = nil) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: bytes).write(to: url)
        if let date {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    @Test("Scans all built-in probes without double-counting nested caches and assigns correct risk tiers")
    func scansFixtureHomeEndToEnd() async throws {
        let home = try makeFixtureHome()
        let sysRoot = try makeFixtureHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: sysRoot)
        }

        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)

        // Safe targets
        try write(home, "Library/Developer/Xcode/DerivedData/MyApp/build.o", bytes: 32_768, modifiedAt: tenDaysAgo)
        try write(home, "Library/Caches/Homebrew/wget.bottle.tar.gz", bytes: 16_384, modifiedAt: now)
        try write(home, "Library/Caches/Google/Chrome/cache_data", bytes: 12_288, modifiedAt: now)
        try write(home, "Library/Caches/com.microsoft.VSCode.ShipIt/update.zip", bytes: 16_384, modifiedAt: now)
        try write(home, "Library/Caches/ms-playwright/chromium.bin", bytes: 8_192, modifiedAt: now)
        try write(home, "Library/Caches/CloudKit/protected.db", bytes: 65_536, modifiedAt: now) // Must be excluded!
        try write(home, ".Trash/old-screenshot.png", bytes: 4_096, modifiedAt: now)
        try write(home, "Library/Logs/old-app.log", bytes: 4_096, modifiedAt: tenDaysAgo)
        try write(home, "Library/Logs/today.log", bytes: 16_384, modifiedAt: now) // Too fresh, must be ignored!

        // Review targets
        try write(home, "Downloads/Installer.dmg", bytes: 24_576, modifiedAt: tenDaysAgo)
        try write(home, "Downloads/Tool.pkg", bytes: 12_288, modifiedAt: tenDaysAgo)
        try write(home, "Downloads/document.pdf", bytes: 65_536, modifiedAt: tenDaysAgo) // Not an installer!
        try write(home, "Library/Application Support/MobileSync/Backup/device1/Manifest.db", bytes: 16_384, modifiedAt: tenDaysAgo)

        let env = ProbeEnvironment(
            homeDirectory: home.path,
            systemRoot: sysRoot.path,
            now: now,
            minimumReportedBytes: 1,
            localSnapshotLister: { ["com.apple.TimeMachine.2026-12-16-100000.local"] }
        )

        let engine = ScanEngine(probes: BuiltInProbes.all(), walker: DirectoryWalker(), environment: env)
        let snapshot = await engine.scan()

        #expect(snapshot.isComplete == true)
        #expect(snapshot.completedProbes == BuiltInProbes.all().count)

        let byID = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })

        // Verify risk tier assignments
        #expect(byID["xcode-derived-data"]?.risk == .safe)
        #expect(byID["homebrew-cache"]?.risk == .safe)
        #expect(byID["chrome-cache"]?.risk == .safe)
        #expect(byID["other-user-caches"]?.risk == .safe)
        #expect(byID["user-trash"]?.risk == .review)
        #expect(byID[OtherUserCachesProbe.downloadsItemID]?.risk == .review)
        #expect(byID["user-logs"]?.risk == .safe)
        #expect(byID["downloads-installers"]?.risk == .review)
        #expect(byID["ios-backups"]?.risk == .review)
        #expect(byID["local-snapshots"]?.risk == .manual)

        // Verify OtherUserCachesProbe excluded Homebrew, Chrome, and CloudKit, and produced sorted per-app children
        let otherCaches = try #require(byID["other-user-caches"])
        #expect(otherCaches.children.count == 1)
        #expect(otherCaches.children[0].bundleIdentifierHint == "com.microsoft.VSCode.ShipIt")
        #expect(otherCaches.children[0].title == "VSCode ShipIt")
        let downloads = try #require(byID[OtherUserCachesProbe.downloadsItemID])
        #expect(downloads.children.map(\.title) == ["ms-playwright"])
        #expect(downloads.children[0].bundleIdentifierHint == nil)
        #expect(otherCaches.bytes == otherCaches.children.reduce(0) { $0 + $1.bytes })

        // Verify OldUserLogsProbe only matched the 10-day-old log, not today's log
        #expect(byID["user-logs"]?.itemCount == 1)

        // Verify DownloadsInstallersProbe matched both installers as individual children, not document.pdf
        let installers = try #require(byID["downloads-installers"])
        #expect(installers.itemCount == 2)
        #expect(installers.children.map(\.title) == ["Installer.dmg", "Tool.pkg"])

        // Verify snapshot totals add up cleanly
        #expect(snapshot.safeBytes > 0)
        #expect(snapshot.reviewBytes > 0)
        #expect(snapshot.reclaimableBytes == snapshot.safeBytes + snapshot.reviewBytes)
    }
}
