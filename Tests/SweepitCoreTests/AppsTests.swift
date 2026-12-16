import Foundation
import Testing
@testable import SweepitCore

private final class TrashLog: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func append(_ path: String) {
        lock.lock()
        paths.append(path)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }
}

/// Temp-directory home + system root with fake `.app` bundles and Library trees. Never touches real data.
private struct AppsFixture {
    let root: URL
    let home: URL
    let sys: URL
    let trash: URL
    let env: ProbeEnvironment

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("sweepit-apps-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        sys = root.appendingPathComponent("sysroot")
        trash = root.appendingPathComponent("simulated-trash")
        for dir in [home, sys, trash, sys.appendingPathComponent("Applications/Utilities"), home.appendingPathComponent("Applications")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        env = ProbeEnvironment(
            homeDirectory: home.path,
            systemRoot: sys.path,
            minimumReportedBytes: 1,
            localSnapshotLister: { [] }
        )
    }

    func cleanup() {
        // Restore write permission on anything a test locked down so the temp tree can be removed.
        if let walker = FileManager.default.enumerator(atPath: root.path) {
            for case let relative as String in walker {
                chmod(root.appendingPathComponent(relative).path, 0o755)
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// Creates `<parent>/<name>.app` with an Info.plist and a binary of `bytes`.
    @discardableResult
    func makeApp(
        in parent: URL? = nil,
        name: String,
        bundleID: String?,
        packageType: String? = "APPL",
        version: String = "1.2.3",
        bytes: Int = 16_384
    ) throws -> String {
        let bundle = (parent ?? sys.appendingPathComponent("Applications")).appendingPathComponent("\(name).app")
        var info: [String: Any] = ["CFBundleShortVersionString": version]
        if let bundleID { info["CFBundleIdentifier"] = bundleID }
        if let packageType { info["CFBundlePackageType"] = packageType }
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try write(plist, to: bundle.appendingPathComponent("Contents/Info.plist"))
        try write(Data(repeating: 1, count: bytes), to: bundle.appendingPathComponent("Contents/MacOS/\(name)"))
        return PathValidator.normalize(bundle.path)
    }

    @discardableResult
    func writeHome(_ relative: String, bytes: Int = 8_192) throws -> String {
        let url = home.appendingPathComponent(relative)
        try write(Data(repeating: 2, count: bytes), to: url)
        return PathValidator.normalize(url.path)
    }

    @discardableResult
    func writeLaunchAgent(_ name: String, _ plist: [String: Any]) throws -> String {
        let url = home.appendingPathComponent("Library/LaunchAgents/\(name)")
        try write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), to: url)
        return PathValidator.normalize(url.path)
    }

    func homePath(_ relative: String) -> String { env.homePath(relative) }

    func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func scanner(
        lastUsed: [String: Date] = [:],
        signing: [String: AppSigningInfo] = [:],
        selfBundlePath: String? = nil
    ) -> AppInventoryScanner {
        AppInventoryScanner(
            environment: env,
            selfBundlePath: selfBundlePath,
            lastUsedProvider: { path in lastUsed[(path as NSString).lastPathComponent] },
            signingInfoProvider: { path in signing[(path as NSString).lastPathComponent] }
        )
    }

    func inventory(_ scanner: AppInventoryScanner? = nil) async throws -> [InstalledApp] {
        try await (scanner ?? self.scanner()).scan().apps
    }

    func engine(running: Set<String> = [], trashLog: TrashLog? = nil) -> ReclaimEngine {
        let trashDir = trash
        return ReclaimEngine(
            environment: env,
            operationLog: OperationLogStore(fileURL: root.appendingPathComponent("log/operations.jsonl")),
            runningBundleIDsProvider: { running },
            trashHandler: { url in
                let dest = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: dest)
                trashLog?.append(url.path)
                return dest
            }
        )
    }

    func run(_ item: ScanItem, app: InstalledApp, engine: ReclaimEngine) async -> ReclaimRunSummary {
        let scoped = engine.replacingPathValidator(AppActionPlanner.validator(for: item, environment: env, selfBundlePath: nil))
        return await scoped.reclaim(
            items: [item],
            options: ReclaimOptions(trashReviewItems: true, skipRunningApps: true),
            expectedKindsByPath: AppActionPlanner.expectedKinds(for: item, app: app)
        )
    }
}

private func app(_ apps: [InstalledApp], _ bundleID: String) throws -> InstalledApp {
    try #require(apps.first { $0.bundleID == bundleID })
}

private func exists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
}

@Suite("App inventory")
struct AppInventoryTests {
    @Test("Lists only provable user app bundles from the three Applications folders")
    func discoversOnlyProvableBundles() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        try fx.makeApp(in: fx.sys.appendingPathComponent("Applications/Utilities"), name: "Tool", bundleID: "com.tool.util")
        try fx.makeApp(in: fx.home.appendingPathComponent("Applications"), name: "Mine", bundleID: "com.me.mine")
        try fx.makeApp(name: "NoID", bundleID: nil)
        try fx.makeApp(name: "BadID", bundleID: "nodots")
        try fx.makeApp(name: "Plugin", bundleID: "com.foo.plugin", packageType: "BNDL")
        try fx.makeApp(in: fx.sys.appendingPathComponent("Applications/Suite"), name: "Nested", bundleID: "com.suite.nested")
        try fx.makeApp(in: fx.root.appendingPathComponent("elsewhere"), name: "Real", bundleID: "com.link.target")
        try FileManager.default.createSymbolicLink(
            atPath: fx.sys.appendingPathComponent("Applications/Linked.app").path,
            withDestinationPath: fx.root.appendingPathComponent("elsewhere/Real.app").path
        )
        try fx.makeApp(in: fx.sys.appendingPathComponent("System/Applications"), name: "Mail", bundleID: "com.apple.mail")

        let lastUsed = Date(timeIntervalSince1970: 1_700_000_000)
        let apps = try await fx.inventory(fx.scanner(lastUsed: ["Foo.app": lastUsed]))
        #expect(Set(apps.map(\.bundleID)) == ["com.foo.bar", "com.tool.util", "com.me.mine"])

        let foo = try app(apps, "com.foo.bar")
        #expect(foo.displayName == "Foo")
        #expect(foo.version == "1.2.3")
        #expect(foo.lastUsed == lastUsed)
        #expect(foo.isSized)
        #expect(try app(apps, "com.me.mine").lastUsed == nil, "Missing Spotlight data stays unknown")

        let discovery = try fx.scanner().discover()
        #expect(discovery.otherKnownBundleIDs.isSuperset(of: ["com.suite.nested", "com.apple.mail", "com.foo.plugin"]))
    }

    @Test("Splits sizes into App, Data and Caches using allocated blocks and counting hard links once")
    func splitsSizes() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let bundle = try fx.makeApp(name: "Foo", bundleID: "com.foo.bar", bytes: 40_000)
        try FileManager.default.linkItem(atPath: bundle + "/Contents/MacOS/Foo", toPath: bundle + "/Contents/MacOS/FooLink")
        try fx.writeHome("Library/Application Support/com.foo.bar/db.sqlite", bytes: 20_000)
        try fx.writeHome("Library/Preferences/com.foo.bar.plist", bytes: 1_000)
        try fx.writeHome("Library/Containers/com.foo.bar/Data/Library/Application Support/state", bytes: 12_000)
        try fx.writeHome("Library/Containers/com.foo.bar/Data/Library/Caches/blob", bytes: 30_000)
        try fx.writeHome("Library/Caches/com.foo.bar/Cache.db", bytes: 50_000)
        try fx.writeHome("Library/Logs/com.foo.bar/app.log", bytes: 4_000)

        let foo = try app(try await fx.inventory(), "com.foo.bar")
        let walker = DirectoryWalker()
        func size(_ relative: String) throws -> Int64 { try walker.measure(at: fx.homePath(relative)).allocatedBytes }

        let containerCaches = fx.homePath("Library/Containers/com.foo.bar/Data/Library/Caches")
        let containerData = try walker.measure(
            at: fx.homePath("Library/Containers/com.foo.bar"),
            excludedPaths: [containerCaches]
        ).allocatedBytes

        let bundleOnce = try walker.measure(at: bundle).allocatedBytes
        #expect(foo.bundleBytes == bundleOnce)
        #expect(bundleOnce < 2 * 40_000, "Hard-linked binary must be counted once")
        #expect(foo.cacheBytes == (try size("Library/Caches/com.foo.bar")) + (try size("Library/Containers/com.foo.bar/Data/Library/Caches")))
        #expect(foo.dataBytes == (try size("Library/Application Support/com.foo.bar"))
            + (try size("Library/Preferences/com.foo.bar.plist"))
            + (try size("Library/Logs/com.foo.bar"))
            + containerData)
        #expect(foo.totalBytes == foo.bundleBytes + foo.dataBytes + foo.cacheBytes)
        #expect(Set(foo.cacheFolders.map(\.location)) == [.caches, .containerCaches])
    }

    @Test("Classifies unused apps by a six-month cutoff and never treats unknown as unused")
    func unusedClassification() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        #expect(AppUsage.isUnused(lastUsed: calendar.date(byAdding: .month, value: -7, to: now), now: now))
        #expect(!AppUsage.isUnused(lastUsed: calendar.date(byAdding: .month, value: -5, to: now), now: now))
        #expect(!AppUsage.isUnused(lastUsed: nil, now: now))
    }
}

@Suite("App leftover matching")
struct AppLeftoverMatchingTests {
    @Test("Matches bundle ID exactly or by 'id.' prefix, never near-misses or display names")
    func bundleIDMatching() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        try fx.makeApp(name: "Bar", bundleID: "com.foo.bar")
        try fx.makeApp(in: fx.home.appendingPathComponent("Applications"), name: "Bar", bundleID: "com.other.bar")
        try fx.writeHome("Library/Application Support/com.foo.bar/a")
        try fx.writeHome("Library/Caches/com.foo.bar.helper/b")
        try fx.writeHome("Library/Preferences/com.foo.bar.plist")
        try fx.writeHome("Library/Saved Application State/com.foo.bar.savedState/c")
        try fx.writeHome("Library/HTTPStorages/com.foo.bar.binarycookies")
        try fx.writeHome("Library/WebKit/com.foo.bar/d")
        let own = [
            "Library/Application Support/com.foo.bar",
            "Library/Caches/com.foo.bar.helper",
            "Library/Preferences/com.foo.bar.plist",
            "Library/Saved Application State/com.foo.bar.savedState",
            "Library/HTTPStorages/com.foo.bar.binarycookies",
            "Library/WebKit/com.foo.bar"
        ].map(fx.homePath)
        let notOwn = [
            try fx.writeHome("Library/Application Support/com.foo.barista/a"),
            try fx.writeHome("Library/Preferences/com.foo.barista.plist"),
            try fx.writeHome("Library/Application Support/Bar/a"),
            try fx.writeHome("Library/Caches/com.foo/a"),
            try fx.writeHome("Library/Application Support/com.other.bar/a")
        ]

        let apps = try await fx.inventory()
        let foo = try app(apps, "com.foo.bar")
        let other = try app(apps, "com.other.bar")
        #expect(Set(foo.folders.map(\.path)) == Set(own))
        for path in notOwn {
            #expect(!foo.folders.contains { path == $0.path || path.hasPrefix($0.path + "/") }, "\(path) must not match com.foo.bar")
        }
        #expect(other.folders.map(\.path) == [fx.homePath("Library/Application Support/com.other.bar")])
    }

    @Test("Leaves data to a more specific installed app, and to nobody when the app is installed twice")
    func ambiguousOwnership() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        try fx.makeApp(name: "Bar", bundleID: "com.foo.bar")
        try fx.makeApp(name: "Bar Pro", bundleID: "com.foo.bar.pro")
        try fx.makeApp(name: "Twin", bundleID: "com.twin.app")
        try fx.makeApp(in: fx.home.appendingPathComponent("Applications"), name: "Twin", bundleID: "com.twin.app")
        try fx.makeApp(in: fx.sys.appendingPathComponent("Applications/Suite"), name: "Hidden", bundleID: "com.foo.bar.hidden")
        try fx.writeHome("Library/Application Support/com.foo.bar.pro/a")
        try fx.writeHome("Library/Application Support/com.foo.bar.hidden/a")
        try fx.writeHome("Library/Application Support/com.twin.app/a")

        let apps = try await fx.inventory()
        #expect(try app(apps, "com.foo.bar").folders.isEmpty)
        #expect(try app(apps, "com.foo.bar.pro").folders.count == 1)
        #expect(apps.filter { $0.bundleID == "com.twin.app" }.allSatisfy { $0.folders.isEmpty })
    }

    @Test("Matches group containers only by team ID, and leaves shared groups alone")
    func groupContainers() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        try fx.makeApp(name: "Word", bundleID: "com.ms.word")
        try fx.makeApp(name: "Excel", bundleID: "com.ms.excel")
        let signing = [
            "Foo.app": AppSigningInfo(teamID: "ABCDE12345", applicationGroups: ["ABCDE12345.shared.foo"]),
            "Word.app": AppSigningInfo(teamID: "MSTEAM0001", applicationGroups: ["MSTEAM0001.Office"]),
            "Excel.app": AppSigningInfo(teamID: "MSTEAM0001", applicationGroups: ["MSTEAM0001.Office"])
        ]
        let byID = fx.homePath("Library/Group Containers/ABCDE12345.com.foo.bar")
        let byEntitlement = fx.homePath("Library/Group Containers/ABCDE12345.shared.foo")
        try fx.writeHome("Library/Group Containers/ABCDE12345.com.foo.bar/a")
        try fx.writeHome("Library/Group Containers/ABCDE12345.shared.foo/a")
        try fx.writeHome("Library/Group Containers/ZZZZZ99999.com.foo.bar/a")
        try fx.writeHome("Library/Group Containers/group.com.foo.bar/a")
        try fx.writeHome("Library/Group Containers/MSTEAM0001.Office/a")

        let apps = try await fx.inventory(fx.scanner(signing: signing))
        #expect(Set(try app(apps, "com.foo.bar").folders.map(\.path)) == [byID, byEntitlement])
        #expect(try app(apps, "com.ms.word").folders.isEmpty)
        #expect(try app(apps, "com.ms.excel").folders.isEmpty)
    }

    @Test("Matches LaunchAgents by name, Label, AssociatedBundleIdentifiers or a program inside the bundle")
    func launchAgents() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let bundle = try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        let matched = [
            try fx.writeLaunchAgent("com.foo.bar.updater.plist", ["Label": "x"]),
            try fx.writeLaunchAgent("agent1.plist", ["Label": "com.foo.bar.sync"]),
            try fx.writeLaunchAgent("agent2.plist", ["Label": "x", "AssociatedBundleIdentifiers": ["com.foo.bar"]]),
            try fx.writeLaunchAgent("agent3.plist", ["Label": "x", "ProgramArguments": [bundle + "/Contents/MacOS/Foo", "--bg"]])
        ]
        try fx.writeLaunchAgent("com.foo.barista.plist", ["Label": "com.foo.barista"])
        try fx.writeLaunchAgent("agent4.plist", ["Label": "com.foo.barista", "Program": "/Applications/Barista.app/Contents/MacOS/B"])
        try fx.writeLaunchAgent("agent5.plist", ["Label": "y", "ProgramArguments": [bundle + "ista.app/Contents/MacOS/X"]])

        let foo = try app(try await fx.inventory(), "com.foo.bar")
        #expect(Set(foo.folders.filter { $0.location == .launchAgent }.map(\.path)) == Set(matched))
    }
}

@Suite("App actions")
struct AppActionTests {
    @Test("Blocks cache clear and uninstall while the app or one of its helpers is running")
    func runningAppBlock() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        let cache = try fx.writeHome("Library/Caches/com.foo.bar/a")
        let foo = try app(try await fx.inventory(), "com.foo.bar")

        for action in [AppAction.clearCache, .uninstall] {
            #expect(AppActionPlanner.block(for: action, app: foo, runningBundleIDs: ["com.foo.bar"]) == .running(appName: "Foo"))
            #expect(AppActionPlanner.block(for: action, app: foo, runningBundleIDs: ["com.foo.bar.helper"]) == .running(appName: "Foo"))
            #expect(AppActionPlanner.block(for: action, app: foo, runningBundleIDs: ["com.foo.barista"]) == nil)
        }

        // Defense in depth: if the app starts between preview and confirm, the engine skips it.
        let item = try #require(AppActionPlanner.cacheClearItem(for: foo))
        let summary = await fx.run(item, app: foo, engine: fx.engine(running: ["com.foo.bar"]))
        #expect(summary.outcomes.allSatisfy { $0.disposition == .skipped })
        #expect(exists(cache))
    }

    @Test("Cache clear targets only caches, deletes them, and empties the container caches in place")
    func cacheOnlyTargets() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let bundle = try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        let data = try fx.writeHome("Library/Application Support/com.foo.bar/keep")
        let containerData = try fx.writeHome("Library/Containers/com.foo.bar/Data/Library/Preferences/keep.plist")
        try fx.writeHome("Library/Containers/com.foo.bar/Data/Library/Caches/blob")
        try fx.writeHome("Library/Caches/com.foo.bar/Cache.db")
        let foo = try app(try await fx.inventory(), "com.foo.bar")

        let item = try #require(AppActionPlanner.cacheClearItem(for: foo))
        let containerCaches = fx.homePath("Library/Containers/com.foo.bar/Data/Library/Caches")
        #expect(item.risk == .safe)
        #expect(Set(item.targetPaths) == [fx.homePath("Library/Caches/com.foo.bar"), containerCaches])
        #expect(item.children.allSatisfy { $0.bundleIdentifierHint == "com.foo.bar" })

        let trashLog = TrashLog()
        let summary = await fx.run(item, app: foo, engine: fx.engine(trashLog: trashLog))
        #expect(summary.failedCount == 0)
        #expect(!exists(fx.homePath("Library/Caches/com.foo.bar")))
        #expect(exists(containerCaches))
        #expect(try FileManager.default.contentsOfDirectory(atPath: containerCaches).isEmpty)
        #expect(exists(data) && exists(containerData) && exists(bundle))
        #expect(trashLog.all.isEmpty, "Safe-tier caches are cleared, not trashed")

        let updated = try app(AppInventorySnapshot(apps: [foo], isComplete: true).applying(summary).apps, "com.foo.bar")
        #expect(updated.cacheBytes == 0)
        #expect(updated.dataBytes == foo.dataBytes)
    }

    @Test("Uninstall moves the bundle and ticked leftovers to the Trash and keeps unticked ones")
    func uninstallToTrash() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let bundle = try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        try fx.writeHome("Library/Application Support/com.foo.bar/a")
        let prefs = try fx.writeHome("Library/Preferences/com.foo.bar.plist")
        try fx.writeHome("Library/Containers/com.foo.bar/Data/Library/Caches/blob")
        let agent = try fx.writeLaunchAgent("com.foo.bar.agent.plist", ["Label": "com.foo.bar.agent"])
        let neighbour = try fx.writeHome("Library/Application Support/com.foo.barista/keep")
        let foo = try app(try await fx.inventory(), "com.foo.bar")

        let candidates = AppActionPlanner.uninstallCandidates(for: foo)
        #expect(candidates.first?.path == bundle)
        #expect(!candidates.contains { $0.location == .containerCaches }, "Removed with its container")

        let item = AppActionPlanner.uninstallItem(for: foo, deselectedPaths: [prefs, bundle])
        #expect(item.targetPaths.contains(bundle), "The bundle can't be unticked")
        #expect(!item.targetPaths.contains(prefs))

        let trashLog = TrashLog()
        let summary = await fx.run(item, app: foo, engine: fx.engine(trashLog: trashLog))
        #expect(summary.failedCount == 0)
        #expect(summary.outcomes.allSatisfy { $0.disposition == .trashed })
        #expect(Set(trashLog.all.map(PathValidator.normalize)) == Set(item.targetPaths))
        #expect(!exists(bundle) && !exists(agent))
        #expect(exists(prefs) && exists(neighbour))
        #expect(AppInventorySnapshot(apps: [foo], isComplete: true).applying(summary).apps.isEmpty)
    }

    @Test("Never offers a bundle the user can't move, or Sweepit itself, for uninstall")
    func notRemovable() async throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let locked = try fx.makeApp(name: "Locked", bundleID: "com.locked.app")
        let me = try fx.makeApp(name: "Sweepit", bundleID: "com.example.renamed")
        chmod(locked, 0o555)

        let apps = try await fx.inventory(fx.scanner(selfBundlePath: me))
        let lockedApp = try app(apps, "com.locked.app")
        #expect(!lockedApp.removability.isRemovable)
        #expect(lockedApp.removability.reason?.contains("never asks for admin") == true)
        #expect(!(try app(apps, "com.example.renamed")).removability.isRemovable)
        guard case .notRemovable = AppActionPlanner.block(for: .uninstall, app: lockedApp, runningBundleIDs: []) else {
            Issue.record("Expected not-removable block")
            return
        }
    }
}

@Suite("App-owned PathValidator")
struct AppOwnedValidatorTests {
    private func expectRefused(_ validator: PathValidator, _ path: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: PathValidationError.self, "\(path) must be refused", sourceLocation: sourceLocation) {
            try validator.validate(path)
        }
    }

    @Test("Refuses system paths, Applications folders, other apps, symlinked bundles and Sweepit itself")
    func refusals() throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }

        let foo = try fx.makeApp(name: "Foo", bundleID: "com.foo.bar")
        let other = try fx.makeApp(name: "Other", bundleID: "com.other.app")
        let sweepit = try fx.makeApp(name: "Sweepit", bundleID: "com.wehyn.sweepit")
        let sysApp = try fx.makeApp(in: fx.sys.appendingPathComponent("System/Applications"), name: "Mail", bundleID: "com.apple.mail")
        let appleLibURL = fx.sys.appendingPathComponent("Library/Apple/System/Library/thing")
        try fx.write(Data(repeating: 3, count: 64), to: appleLibURL)
        let appleLib = PathValidator.normalize(appleLibURL.path)
        try fx.makeApp(in: fx.root.appendingPathComponent("elsewhere"), name: "Real", bundleID: "com.link.target")
        let linked = fx.sys.appendingPathComponent("Applications/Linked.app").path
        try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: fx.root.appendingPathComponent("elsewhere/Real.app").path)
        let otherData = try fx.writeHome("Library/Application Support/com.other.app/a")
        let fooContainer = fx.homePath("Library/Containers/com.foo.bar")
        try fx.writeHome("Library/Containers/com.foo.bar/Data/Documents/secret")
        let appleSyncCache = (try fx.writeHome("Library/Caches/com.apple.Safari/a") as NSString).deletingLastPathComponent

        let applications = fx.sys.appendingPathComponent("Applications").path
        let targets = [
            foo, sweepit, sysApp, appleLib, linked, fooContainer, appleSyncCache,
            applications, applications + "/Utilities", fx.homePath("Applications"),
            fx.homePath("Library/Containers"), fx.homePath("Library/Preferences"),
            "/System/Applications/Mail.app", "/Library/Apple/System", "/Applications", "/Applications/Safari.app"
        ]
        let validator = PathValidator.forAppOwnedTargets(targets, environment: fx.env, selfBundlePath: sweepit)

        #expect(try validator.validate(foo, expectedKind: .directory).preserveContainer == false)
        #expect(try validator.validate(fooContainer).path == fooContainer)

        for path in [
            sweepit, sweepit + "/Contents/Info.plist", sysApp, appleLib, linked, appleSyncCache,
            applications, applications + "/Utilities", fx.homePath("Applications"),
            fx.homePath("Library/Containers"), fx.homePath("Library/Preferences"),
            "/System/Applications/Mail.app", "/Library/Apple/System", "/Applications", "/Applications/Safari.app",
            other, (otherData as NSString).deletingLastPathComponent,
            foo + "/Contents/Info.plist", fooContainer + "/Data/Documents/secret", fx.homePath("Library/Caches/com.foo.bar")
        ] {
            expectRefused(validator, path)
        }

        // Sweepit's own bundle stays protected by bundle ID even when its path is unknown.
        let apps = try fx.scanner().discover().apps
        #expect(!(try app(apps, "com.wehyn.sweepit")).removability.isRemovable)

        // The default validator still refuses app bundles and protected app-data folders.
        let defaultValidator = PathValidator(environment: fx.env, selfBundlePath: nil)
        expectRefused(defaultValidator, foo)
        expectRefused(defaultValidator, fooContainer)
    }

    @Test("Only classifies direct, bundle-ID-shaped children of app-owned folders")
    func classification() throws {
        let fx = try AppsFixture()
        defer { fx.cleanup() }
        let env = fx.env
        #expect(AppOwnedLocation.classify(env.systemPath("Applications/Foo.app"), environment: env) == .bundle)
        #expect(AppOwnedLocation.classify(env.systemPath("Applications/Utilities/Foo.app"), environment: env) == .bundle)
        #expect(AppOwnedLocation.classify(env.systemPath("Applications/Suite/Foo.app"), environment: env) == nil)
        #expect(AppOwnedLocation.classify(env.systemPath("Applications/Foo"), environment: env) == nil)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Preferences/com.foo.bar.plist"), environment: env) == .preferences)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Preferences/ByHost/com.foo.bar.plist"), environment: env) == nil)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Application Support/Foo"), environment: env) == nil)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Group Containers/group.com.foo"), environment: env) == nil)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Containers/com.foo.bar/Data/Library/Caches"), environment: env) == .containerCaches)
        #expect(AppOwnedLocation.classify(env.homePath("Library/Containers/com.foo.bar/Data"), environment: env) == nil)
        #expect(AppOwnedLocation.name("com.foo.barista", matchesBundleID: "com.foo.bar") == false)
        #expect(AppOwnedLocation.name("COM.Foo.Bar.helper", matchesBundleID: "com.foo.bar"))
        #expect(AppOwnedLocation.name("com.vendor.plist", matchesBundleID: "com.vendor"))
        #expect(!AppOwnedLocation.name("com.vendor.otherapp", matchesBundleID: "com.vendor"), "Two-part IDs never claim a namespace")
    }
}
