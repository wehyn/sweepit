import Foundation
import Testing
@testable import SweepitCore

private struct Fixture {
    let root: URL
    let env: ProbeEnvironment

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-rules-\(UUID().uuidString)")
        for name in ["home", "sys"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        env = ProbeEnvironment(
            homeDirectory: root.appendingPathComponent("home").path,
            systemRoot: root.appendingPathComponent("sys").path,
            minimumReportedBytes: 1,
            localSnapshotLister: { [] }
        )
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(at path: String, _ text: String? = nil, idleDays: Double = 0) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try (text ?? String(repeating: "x", count: 8_192)).write(toFile: path, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: env.now.addingTimeInterval(-idleDays * 86_400)], ofItemAtPath: path)
        return path
    }

    @discardableResult
    func write(_ relative: String, _ text: String? = nil, idleDays: Double = 0) throws -> String {
        try write(at: env.homePath(relative), text, idleDays: idleDays)
    }

    func installApp(_ path: String, bundleID: String) throws {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": bundleID], format: .xml, options: 0
        )
        try write(at: env.systemPath("\(path)/Contents/Info.plist"), String(decoding: plist, as: UTF8.self))
    }

    func hardLink(_ existing: String, _ relative: String) throws {
        let path = env.homePath(relative)
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try FileManager.default.linkItem(atPath: existing, toPath: path)
    }

    func run(_ probe: any StorageProbe) async throws -> [ScanItem] {
        try await probe.run(walker: DirectoryWalker(), environment: env)
    }

    func artifacts(userFolders: [String] = []) async throws -> Set<String> {
        let items = try await run(ProjectArtifactsProbe(userFolders: { userFolders.map(env.homePath) }))
        let prefix = env.homeDirectory + "/"
        return Set(items.flatMap(\.targetPaths).map { String($0.dropFirst(prefix.count)) })
    }
}

@Suite("Case-insensitive rules")
struct CaseInsensitiveRuleTests {
    @Test("Refused home folders stay refused in any case", arguments: ["library", "LIBRARY/x", "pictures", "Music/a", "movies"])
    func refusedScanRoots(relative: String) throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(!ProjectArtifactRules.isAcceptableScanRoot(f.env.homePath(relative), environment: f.env))
    }

    @Test("Discord's cache is left to its own probe in any case")
    func discord() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Application Support/Discord/Cache/Cache_Data/f_1")
        try f.write("Library/Application Support/Discord/Code Cache/x")
        let found = try AppSupportCacheRules.findMatchedDirectories(in: f.env, tier: .safe)
        #expect(found.map(\.relativePathBelowApp) == ["Code Cache"])
    }

    @Test("A cache with a dedicated probe is not listed twice when its case differs")
    func dedicatedCaches() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/homebrew/bottle")
        #expect(try await f.run(OtherUserCachesProbe()).isEmpty)
    }

    @Test("A project folder added in another case is scanned once")
    func scanRootsOnce() throws {
        let f = try Fixture(); defer { f.cleanup() }
        for name in ["Code", "code"] {
            try FileManager.default.createDirectory(atPath: f.env.homePath(name), withIntermediateDirectories: true)
        }
        let roots = ProjectArtifactRules.scanRoots(userFolders: [f.env.homePath("code")], environment: f.env)
        #expect(roots == [f.env.homePath("Code")])
    }
}

@Suite("Trash and simulator items")
struct TrashAndSimulatorTests {
    @Test("The Trash is Review, because nothing in it is rebuilt")
    func trash() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(".Trash/a")
        let item = try #require(await f.run(TrashProbe()).first)
        #expect(item.risk == .review)
        #expect(item.isTrash)
    }

    private let images = "Library/Developer/CoreSimulator/Images"

    @Test("Devices and runtime images are separate items, each removed in one way")
    func split() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Developer/CoreSimulator/Devices/A/data")
        for name in ["A.dmg", "B/image", "images.plist", ".hidden", "Inbox/partial", "mnt/x"] {
            try f.write(at: f.env.systemPath("\(images)/\(name)"))
        }
        let items = try await f.run(SimulatorRuntimesProbe())
        try #require(items.map(\.id) == ["simulator-runtimes", "simulator-runtime-images"])
        #expect(items.map(\.title) == ["Simulator devices", "Simulator runtimes"])
        #expect(items.map(\.requiresAdmin) == [false, true])
        #expect(items.map { $0.movesToTrash(trashReviewItems: true) } == [true, false])
        #expect(items[0].targetPaths == [f.env.homePath("Library/Developer/CoreSimulator/Devices")])
        #expect(Set(items[1].targetPaths) == Set(["A.dmg", "B"].map { f.env.systemPath("\(images)/\($0)") }))
        #expect(items[1].children.map(\.path) == items[1].targetPaths)

        let conflicts = RunningAppDetector().detectConflicts(for: items, runningBundleIDs: ["com.apple.dt.Xcode"])
        #expect(conflicts.count == 3)
    }

    @Test("An images folder without images yields no item, so no password prompt")
    func registryOnly() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(at: f.env.systemPath("\(images)/images.plist"))
        try FileManager.default.createDirectory(
            atPath: f.env.systemPath("\(images)/empty"), withIntermediateDirectories: true
        )
        #expect(try await f.run(SimulatorRuntimesProbe()).isEmpty)
    }
}

@Suite("~/Library/Caches rules")
struct UserCacheRuleTests {
    private func isProtected(_ f: Fixture, id: String? = nil, name: String? = nil) async throws -> Bool {
        let items = try await f.run(OtherUserCachesProbe())
        #expect(!items.isEmpty)
        return !RunningAppDetector().detectConflicts(
            for: items, runningBundleIDs: Set([id].compactMap { $0 }), runningAppNames: Set([name].compactMap { $0 })
        ).isEmpty
    }

    @Test("A running app protects its cache folder even when the app is not in an Applications folder", arguments: [
        ("Firefox", "org.mozilla.firefox"), ("Firefox", "org.mozilla.nightly"), ("zen", "app.zen-browser.zen"),
        ("company.thebrowser.Browser", "company.thebrowser.Browser"),
        ("ru.keepcoder.Telegram", "ru.keepcoder.Telegram"), ("md.obsidian", "md.obsidian"), ("notion.id", "notion.id"),
        ("notion.id.ShipIt", "notion.id"), ("com.linear", "com.linear"), ("Microsoft Edge", "com.microsoft.edgemac"),
        ("BraveSoftware", "com.brave.Browser"), ("BraveSoftware", "com.brave.Browser.nightly"),
        ("Microsoft", "com.microsoft.Word"), ("Mozilla", "org.mozilla.thunderbird"), ("Google/Earth", "com.google.GoogleEarth")
    ])
    func protectedByBundleID(folder: String, running: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/\(folder)/data")
        #expect(try await isProtected(f, id: running))
    }

    @Test("A running app's name protects its cache folder", arguments: [
        ("Firefox", "Firefox"), ("Some Editor", "Some Editor"), ("some-editor", "Some Editor (Beta)"),
        ("BraveSoftware", "Brave Browser")
    ])
    func protectedByName(folder: String, running: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/\(folder)/data")
        #expect(try await isProtected(f, name: running))
    }

    @Test("Short and similar names do not match unrelated apps", arguments: [
        ("Code", "com.apple.dt.Xcode", "Xcode"), ("Cache", "com.example.cachecleaner", "Cache Cleaner"),
        ("com.linear", "com.linearity.curve", "Linearity Curve"), ("Yarn", "com.microsoft.VSCode", "Code")
    ])
    func unrelated(folder: String, id: String, name: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/\(folder)/data")
        #expect(try await !isProtected(f, id: id, name: name))
    }

    @Test("An installed app's bundle ID becomes the hint of its cache folder")
    func installedHint() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.installApp("Applications/Some Editor.app", bundleID: "xyz.example.editor")
        try f.write("Library/Caches/Some Editor/data")
        let child = try #require(await f.run(OtherUserCachesProbe()).first?.children.first)
        #expect(child.bundleIdentifierHint == "xyz.example.editor")
        #expect(child.title == "Some Editor")
    }

    @Test("Large tool downloads are Review in both cache folders", arguments: HomeCacheRules.largeDownloadNames.sorted())
    func downloads(name: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/\(name)/data")
        try f.write(".cache/\(name)/data")
        let items = try await f.run(OtherUserCachesProbe()) + f.run(HomeDotCacheProbe())
        #expect(items.map(\.id) == ["user-cache-downloads", "home-cache-review"])
        #expect(items.allSatisfy { $0.risk == .review })
        #expect(!HomeCacheRules.safeDirectoryNames.contains(name))
    }

    @Test("Only caches of known apps and tools are Safe", arguments: [
        ("com.example.app", true), ("com.example.app.ShipIt", true), ("Yarn", true), ("CocoaPods", true),
        ("Mozilla", true), ("Google/Earth", true), ("Some Editor", true), ("some-editor-updater", true),
        ("xyz.example.editor.ShipIt", true), ("t3code-updater", true),
        ("SomeEditor", true), ("cursor", true), ("some-v2", false), ("some-editor-dev", false), ("arc", false), ("signal", false),
        ("rclone", false), ("deno", false), ("Deno", false), ("my-notes", false), ("unknown-updater", false)
    ])
    func unrecognized(folder: String, isSafe: Bool) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.installApp("Applications/Some Editor.app", bundleID: "xyz.example.editor")
        try f.installApp("Applications/Cursor Editor.app", bundleID: "com.todesktop.230313mzl4w4u92")
        try f.write("Library/Caches/\(folder)/data")
        let item = try #require(await f.run(OtherUserCachesProbe()).first)
        #expect(item.id == (isSafe ? "other-user-caches" : "user-cache-unrecognized"))
        #expect(item.risk == (isSafe ? .safe : .review))
        #expect(item.movesToTrash(trashReviewItems: true) == !isSafe)
    }

    @Test("App caches and downloads are separate items with their own totals")
    func separateItems() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("Library/Caches/com.example.app/data")
        try f.write("Library/Caches/Cypress/data")
        let items = try await f.run(OtherUserCachesProbe())
        try #require(items.map(\.id) == ["other-user-caches", "user-cache-downloads"])
        #expect(items.map(\.risk) == [.safe, .review])
        #expect(items.allSatisfy { $0.children.count == 1 && $0.bytes == $0.children[0].bytes })
        #expect(items[1].children[0].id.hasPrefix("user-cache-downloads::"))
    }

    @Test("Caches of macOS services are left out; caches of Apple apps stay")
    func systemCaches() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.installApp("System/Applications/Music.app", bundleID: "com.apple.Music")
        try f.installApp("Applications/Xcode.app", bundleID: "com.apple.dt.Xcode")
        for name in ["com.apple.Music", "com.apple.dt.Xcode", "com.apple.helpd", "com.apple.akd", "GeoServices", "GameKit"] {
            try f.write("Library/Caches/\(name)/data")
        }
        let paths = try await f.run(OtherUserCachesProbe()).flatMap(\.targetPaths)
        #expect(Set(paths.map { ($0 as NSString).lastPathComponent }) == ["com.apple.Music", "com.apple.dt.Xcode"])
    }
}

@Suite("Project artifact guards")
struct ProjectArtifactGuardTests {
    @Test("Artifact names count only beside their project file", arguments: [
        ("Pods", "Podfile"), (".build", "Package.swift"), (".next", "package.json"), (".gradle", "build.gradle"),
        (".gradle", "build.gradle.kts"), (".gradle", "settings.gradle"), (".gradle", "settings.gradle.kts")
    ])
    func guards(name: String, marker: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("dev/app/main.c", idleDays: 30)
        try f.write("dev/app/\(name)/out", idleDays: 30)
        #expect(try await f.artifacts().isEmpty)
        try f.write("dev/app/\(marker)", idleDays: 30)
        #expect(try await f.artifacts() == ["dev/app/\(name)"])
    }

    @Test("build counts only when the project's .gitignore lists it", arguments: [
        (nil, false), ("node_modules\n", false), ("build\n", true), ("# out\r\n/build/\r\n", true), ("build/\n", true),
        ("/build", true), ("build/*.log\n", false), ("rebuild\n", false), ("build/\n!build/icon.icns\n", false)
    ] as [(String?, Bool)])
    func build(gitignore: String?, expected: Bool) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("dev/app/package.json", idleDays: 30)
        try f.write("dev/app/build/out.js", idleDays: 30)
        if let gitignore { try f.write("dev/app/.gitignore", gitignore, idleDays: 30) }
        #expect(try await f.artifacts() == (expected ? ["dev/app/build"] : []))
    }

    @Test("Work anywhere in a repository keeps its quiet packages active", arguments: [".git/HEAD", ".git"])
    func monorepo(git: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        for package in ["quiet", "busy"] {
            try f.write("dev/mono/\(package)/package.json", idleDays: 30)
            try f.write("dev/mono/\(package)/node_modules/a.js")
        }
        try f.write("dev/mono/busy/index.js", idleDays: 1)
        // Without a repository each package is judged by itself.
        #expect(try await f.artifacts() == ["dev/mono/quiet/node_modules"])

        try f.write("dev/mono/\(git)", idleDays: 30)
        #expect(try await f.artifacts().isEmpty)

        try f.write("dev/mono/busy/index.js", idleDays: 30)
        #expect(try await f.artifacts().count == 2)
    }

    @Test("A repository above the scan root is not considered")
    func repositoryOutsideRoot() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(".git/HEAD")
        try f.write("notes.txt")
        try f.write("dev/app/package.json", idleDays: 30)
        try f.write("dev/app/node_modules/a.js")
        #expect(try await f.artifacts() == ["dev/app/node_modules"])
    }
}

@Suite("Hard-linked packages")
struct HardLinkedPackageTests {
    private func pnpmStore(_ f: Fixture) async -> ScanItem? {
        await ScanEngine(probes: BuiltInProbes.all(), environment: f.env).scan().items.first { $0.id == "pnpm-store" }
    }

    @Test("The pnpm store is Review and counts only packages no project uses")
    func store() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let used = try f.write("Library/pnpm/store/v10/files/used")
        try f.hardLink(used, "dev/app/node_modules/pkg/index.js")
        #expect(await pnpmStore(f) == nil)

        let unused = try f.write("Library/pnpm/store/v10/files/unused")
        // Links between the store's own folders are freed together.
        try f.hardLink(unused, "Library/pnpm/store/v3/files/unused")
        let item = try #require(await pnpmStore(f))
        #expect(item.risk == .review)
        #expect(try item.bytes == DirectoryWalker().measure(at: unused).allocatedBytes)
    }

    @Test("node_modules counts only files that are not linked from a store")
    func nodeModules() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write("dev/app/package.json", idleDays: 30)
        let stored = try f.write("Library/pnpm/store/v10/files/a")
        try f.hardLink(stored, "dev/app/node_modules/a.js")
        #expect(try await f.artifacts().isEmpty)
        let own = try f.write("dev/app/node_modules/own.js")
        let item = try #require(await f.run(ProjectArtifactsProbe()).first)
        #expect(try item.bytes == DirectoryWalker().measure(at: own).allocatedBytes)
    }
}

@Suite("Honest scan results")
struct HonestScanTests {
    @Test("Files also linked from elsewhere don't count, because deleting them frees nothing")
    func hardLinks() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let places: [(path: String, probe: any StorageProbe)] = [
            ("Library/Logs/a.log", OldUserLogsProbe()),
            ("Library/Developer/CoreSimulator/Devices/A/data", SimulatorRuntimesProbe()),
            ("Downloads/a.dmg", DownloadsInstallersProbe()),
            ("Library/Application Support/MobileSync/Backup/A/data", IOSBackupsProbe()),
            ("Library/Application Support/One/GPUCache/x", AppSupportCachesProbe()),
            ("Library/Application Support/One/Service Worker/x", AppSupportServiceWorkersProbe()),
            (".nvm/.cache/node.tar", KnownCleanupProbe(kind: .nvmDownloads))
        ]
        for (index, place) in places.enumerated() {
            let file = try f.write(place.path, idleDays: 30)
            #expect(try await f.run(place.probe).count == 1, "\(place.path)")
            try f.hardLink(file, "kept/\(index)")
            #expect(try await f.run(place.probe).isEmpty, "\(place.path)")
        }
    }

    private struct FailingProbe: StorageProbe {
        let id = "failing"
        func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
            throw CocoaError(.fileReadUnknown)
        }
    }

    @Test("A failed check is counted instead of passing for an empty one")
    func failedProbe() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let snapshot = await ScanEngine(probes: [FailingProbe(), TrashProbe()], environment: f.env).scan()
        #expect(snapshot.isComplete)
        #expect(snapshot.items.isEmpty)
        #expect(snapshot.unfinishedProbes == 1)
    }

    @Test("Folders that can't be read are counted; missing ones are not", arguments: [
        ".Trash", "Library/Caches", ".cache", "Downloads"
    ])
    func unreadable(folder: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let engine = ScanEngine(probes: BuiltInProbes.all(), environment: f.env)
        #expect(await engine.scan().unfinishedProbes == 0)

        let path = f.env.homePath(folder)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        #expect(chmod(path, 0) == 0)
        defer { chmod(path, 0o755) }
        #expect(await engine.scan().unfinishedProbes > 0)
    }
}

@Suite("Unreadable folders beside readable ones")
struct PartlyUnreadableTests {
    @Test("A folder that could not be read is reported although the same check found something else", arguments: [
        "Library/Caches/rclone", "Library/Caches/Google", ".cache/locked", "dev", "Documents",
        "Library/Application Support/Two", "Library/Application Support/Firefox/Profiles", ".nvm/versions/node",
        ".nvm", ".vscode/extensions", ".cursor/extensions", ".local/share/claude/versions"
    ])
    func reported(folder: String) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        for readable in ["Library/Caches/com.example.app", ".cache/pip", "Library/Application Support/One/GPUCache"] {
            try f.write(readable + "/data")
        }
        try f.write(folder + "/data")
        // An unreadable folder that an item does show must not hide the other one.
        let shown = f.env.homePath("Library/Caches/com.example.app/locked")
        try f.write(at: shown + "/data")
        #expect(chmod(shown, 0) == 0)
        defer { chmod(shown, 0o755) }
        let engine = ScanEngine(probes: BuiltInProbes.all(), environment: f.env)
        let before = await engine.scan()
        #expect(before.unfinishedProbes == 0)

        let path = f.env.homePath(folder)
        #expect(chmod(path, 0) == 0)
        defer { chmod(path, 0o755) }
        let after = await engine.scan()
        #expect(after.unfinishedProbes > 0)
        #expect(after.items.count >= 3)
    }
}

/// Runs until cancelled and records both ends.
private struct EndlessProbe: StorageProbe {
    let id = "endless"
    let started: AsyncStream<Void>.Continuation
    let stopped: AsyncStream<Void>.Continuation

    func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        started.yield()
        defer { stopped.yield() }
        while true { try await Task.sleep(for: .milliseconds(5)) }
    }
}

@Suite("Scan sharing and cancellation")
struct ScanSharingTests {
    @Test("One scan reads apps and Application Support once; the next scan reads them again")
    func sharedPerScan() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let support = "Library/Application Support"
        try f.write("\(support)/One/GPUCache/x")
        let first = f.env.startingScan()
        #expect(try await first.appSupportDirectories(tier: .safe).count == 1)
        #expect(await first.appResolver().resolve(folderName: "One").bundleID == nil)

        try f.write("\(support)/Two/Service Worker/x")
        try f.installApp("Applications/One.app", bundleID: "xyz.example.one")
        #expect(try await first.appSupportDirectories(tier: .review).isEmpty)
        #expect(await first.appResolver().resolve(folderName: "One").bundleID == nil)

        let second = f.env.startingScan()
        #expect(try await second.appSupportDirectories(tier: .safe).count == 1)
        #expect(try await second.appSupportDirectories(tier: .review).count == 1)
        #expect(await second.appResolver().resolve(folderName: "One").bundleID == "xyz.example.one")
    }

    @Test("Cancelling the consumer stops running probes", .timeLimit(.minutes(1)))
    func cancellation() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (stopped, stoppedContinuation) = AsyncStream<Void>.makeStream()
        let engine = ScanEngine(
            probes: [EndlessProbe(started: startedContinuation, stopped: stoppedContinuation)], environment: f.env
        )
        let consumer = Task { for await _ in engine.scanStream() {} }
        for await _ in started { break }
        consumer.cancel()
        // Ends at the time limit if the probe was left running.
        for await _ in stopped { break }
    }
}
