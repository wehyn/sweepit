import Foundation
import Testing
@testable import SweepitCore

private struct Fixture {
    let root: URL
    let env: ProbeEnvironment
    let now = Date()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-known-\(UUID().uuidString)")
        for name in ["home", "sys/Applications", "usercache", "trash"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        env = ProbeEnvironment(
            homeDirectory: root.appendingPathComponent("home").path,
            systemRoot: root.appendingPathComponent("sys").path,
            now: now,
            minimumReportedBytes: 1,
            userCacheDirectory: root.appendingPathComponent("usercache").path + "/",
            localSnapshotLister: { [] }
        )
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// Writes `text` (or filler) at a path relative to the fake home.
    @discardableResult
    func write(_ relative: String, _ text: String = String(repeating: "x", count: 8_192)) throws -> String {
        try write(at: env.homePath(relative), text)
    }

    @discardableResult
    func write(at path: String, _ text: String = String(repeating: "x", count: 8_192)) throws -> String {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    func link(_ relative: String, to target: String) throws {
        let path = env.homePath(relative)
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: env.homePath(target))
    }

    func age(_ relative: String, days: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: env.homePath(relative)
        )
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: env.homePath(relative)) }

    func targets(_ kind: KnownCleanupKind) -> [String] {
        KnownCleanupRules.targets(for: kind, environment: env).map(\.path)
    }

    func scan(_ kind: KnownCleanupKind) async throws -> ScanItem? {
        try await KnownCleanupProbe(kind: kind).run(walker: DirectoryWalker(), environment: env).first
    }

    /// Cleans `item` the way the app does: a validator scoped to its reported paths.
    func clean(
        _ item: ScanItem, running: Set<String> = [], commandLines: [String] = []
    ) async throws -> ReclaimRunSummary {
        let validator = PathValidator(environment: env, selfBundlePath: nil).addingKnownCleanupTargets(
            item.children.map(\.path), kinds: Set([KnownCleanupKind(rawValue: item.id)].compactMap { $0 })
        )
        let trash = root.appendingPathComponent("trash")
        return await ReclaimEngine(
            environment: env,
            pathValidator: validator,
            operationLog: nil,
            runningBundleIDsProvider: { running },
            commandLinesProvider: { commandLines },
            trashHandler: { url in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
        ).reclaim(items: [item])
    }
}

@Suite("Known cleanups")
struct KnownCleanupTests {
    @Test("Editor extension downloads are emptied in place, and skipped while the editor runs")
    func editorDownloads() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let folder = "Library/Application Support/Code/CachedExtensionVSIXs"
        try f.write("\(folder)/.006ccf11-2354-4f31-9cbe-67d99ed607af")
        try f.write("Library/Application Support/Code/User/settings.json")

        let item = try #require(await f.scan(.editorExtensionDownloads))
        #expect(item.risk == .safe)
        #expect(try await f.clean(item, running: ["com.microsoft.VSCode"]).skippedCount == 1)
        #expect(f.exists("\(folder)/.006ccf11-2354-4f31-9cbe-67d99ed607af"))

        #expect(try await f.clean(item).deletedCount == 1)
        #expect(f.exists(folder))
        #expect(!f.exists("\(folder)/.006ccf11-2354-4f31-9cbe-67d99ed607af"))
        #expect(f.exists("Library/Application Support/Code/User/settings.json"))
    }

    @Test("Only old, unregistered staging folders count as abandoned installs")
    func abandonedInstalls() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let root = ".vscode/extensions"
        let old = ".ec734443-1b7d-4dbc-90c0-ce65afdb2bca"
        let fresh = ".006ccf11-2354-4f31-9cbe-67d99ed607af"
        let registered = ".07e17898-0159-4fed-b18f-2c14ceebb636"
        for name in [old, fresh, registered, "ms-python.python-1.0.0"] { try f.write("\(root)/\(name)/package.json") }
        for name in [old, registered, "ms-python.python-1.0.0"] { try f.age("\(root)/\(name)", days: 30) }

        #expect(f.targets(.abandonedEditorInstalls).isEmpty) // no registry to check against
        try f.write("\(root)/extensions.json", "[{\"relativeLocation\":\"\(registered)\"}]")
        #expect(f.targets(.abandonedEditorInstalls) == [f.env.homePath("\(root)/\(old)")])
    }

    @Test("Google Updater's cache is skipped while the updater runs beside it")
    func googleUpdater() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let updater = "Library/Application Support/Google/GoogleUpdater"
        try f.write("\(updater)/crx_cache/8838b2a5")
        try f.write("\(updater)/prefs.json")
        let item = try #require(await f.scan(.googleUpdaterDownloads))

        let running = [f.env.homePath("\(updater)/160.0/GoogleUpdater.app/Contents/MacOS/GoogleUpdater") + " --wake"]
        #expect(try await f.clean(item, commandLines: running).skippedCount == 1)
        #expect(try await f.clean(item).deletedCount == 1)
        #expect(!f.exists("\(updater)/crx_cache/8838b2a5"))
        #expect(f.exists("\(updater)/prefs.json"))
    }

    @Test("Claude Code keeps the current version, newer ones, and any still running")
    func claudeVersions() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let root = ".local/share/claude/versions"
        for version in ["2.1.99", "2.1.353", "2.1.355", "2.1.356"] { try f.write("\(root)/\(version)") }
        #expect(f.targets(.oldClaudeCodeVersions).isEmpty) // current version unknown

        try f.link(".local/bin/claude", to: "\(root)/2.1.355")
        let item = try #require(await f.scan(.oldClaudeCodeVersions))
        #expect(Set(item.children.map(\.path)) == Set(["2.1.99", "2.1.353"].map { f.env.homePath("\(root)/\($0)") }))

        let summary = try await f.clean(item, commandLines: [f.env.homePath("\(root)/2.1.353")])
        #expect((summary.deletedCount, summary.skippedCount, summary.failedCount) == (1, 1, 0))
        #expect(!f.exists("\(root)/2.1.99"))
        for kept in ["2.1.353", "2.1.355", "2.1.356"] { #expect(f.exists("\(root)/\(kept)")) }
    }

    @Test("A version that became current after the scan is refused")
    func recheckedAtDeleteTime() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let root = ".local/share/claude/versions"
        for version in ["2.1.353", "2.1.355"] { try f.write("\(root)/\(version)") }
        try f.link(".local/bin/claude", to: "\(root)/2.1.355")
        let item = try #require(await f.scan(.oldClaudeCodeVersions))

        try FileManager.default.removeItem(atPath: f.env.homePath(".local/bin/claude"))
        try f.link(".local/bin/claude", to: "\(root)/2.1.353")
        #expect(try await f.clean(item).failedCount == 1)
        #expect(f.exists("\(root)/2.1.353"))
    }

    @Test("Graphics caches cover third-party shader folders only and respect running helpers' app")
    func graphicsCaches() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let cache = try #require(f.env.userCacheDirectory)
        let shader = try f.write(at: "\(cache)notion.id.helper/com.apple.metal/lib.bin")
        let other = try f.write(at: "\(cache)notion.id.helper/state.db")
        let apple = try f.write(at: "\(cache)com.apple.Safari/com.apple.metal/lib.bin")

        let item = try #require(await f.scan(.graphicsCaches))
        #expect(item.children.count == 1)
        #expect(try await f.clean(item, running: ["notion.id"]).skippedCount == 1)
        let summary = try await f.clean(item)
        #expect(summary.deletedCount == 1, "\(summary.outcomes)")
        #expect(!FileManager.default.fileExists(atPath: shader))
        #expect(FileManager.default.fileExists(atPath: other))
        #expect(FileManager.default.fileExists(atPath: apple))
    }

    @Test("App updates are stale only when older than the installed app", arguments: [
        ("7.48.0", 1), ("7.40.0", 0), ("7.9.0", 0)
    ])
    func staleUpdates(installed: String, expected: Int) throws {
        let f = try Fixture(); defer { f.cleanup() }
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "notion.id", "CFBundleName": "Notion",
                               "CFBundleShortVersionString": installed],
            format: .xml, options: 0
        )
        try f.write(at: f.env.systemPath("Applications/Notion.app/Contents/Info.plist"),
                    String(decoding: plist, as: UTF8.self))
        let pending = "Library/Application Support/Caches/notion-updater/pending"
        try f.write("\(pending)/update-info.json", #"{"fileName":"Notion-arm64-7.40.0.zip"}"#)
        #expect(f.targets(.staleAppUpdates).count == expected)
    }

    @Test("Browser site caches leave site databases, extensions and symlinks alone")
    func browserCaches() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let storage = "Library/Application Support/zen/Profiles/abc.Default (release)/storage/default"
        try f.write("\(storage)/https+++example.com^partitionKey=x/cache/caches.sqlite")
        try f.write("\(storage)/https+++example.com^partitionKey=x/idb/data.sqlite")
        try f.write("\(storage)/moz-extension+++1234/cache/caches.sqlite")
        try f.write("elsewhere/file")
        try f.link("\(storage)/https+++linked.com/cache", to: "elsewhere")

        let item = try #require(await f.scan(.browserSiteCaches))
        #expect(item.risk == .review)
        #expect(item.children.map(\.title) == ["Zen · example.com"])
        #expect(try await f.clean(item).trashedCount == 1)
        #expect(f.exists("\(storage)/https+++example.com^partitionKey=x/idb/data.sqlite"))
    }

    @Test("Node versions reachable from any alias are kept; nothing is offered without a default")
    func nodeVersions() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        for version in ["v9.1.0", "v18.0.0", "v20.20.0", "v24.9.0", "v24.11.0"] {
            try f.write(".nvm/versions/node/\(version)/bin/node")
        }
        #expect(f.targets(.unusedNodeVersions).isEmpty)
        try f.write(".nvm/alias/default", "lts/*\n")
        #expect(f.targets(.unusedNodeVersions).isEmpty)
        try f.write(".nvm/alias/lts/*", "lts/krypton\n")
        try f.write(".nvm/alias/lts/krypton", "v24.11.0\n")
        try f.write(".nvm/alias/work", "18\n")

        let item = try #require(await f.scan(.unusedNodeVersions))
        #expect(Set(item.children.map(\.title)) == ["Node v9.1.0", "Node v20.20.0", "Node v24.9.0"])
        #expect(item.alwaysMovesToTrash)
    }

    @Test("The validator ignores paths the rules do not return")
    func validatorScope() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(".nvm/.cache/bin/node.tar.xz")
        try f.write(".nvm/versions/node/v24.11.0/bin/node")
        let paths = [".nvm", ".nvm/versions", ".nvm/versions/node/v24.11.0"].map(f.env.homePath)
        let validator = PathValidator(environment: f.env, selfBundlePath: nil)
            .addingKnownCleanupTargets(paths, kinds: Set(KnownCleanupKind.allCases))
        for path in paths {
            #expect(throws: PathValidationError.self) { try validator.validate(path) }
        }
    }
}

@Suite("Tightened Safe rules")
struct TightenedSafeRulesTests {
    @Test("npm cleaning leaves npx tools in place")
    func npmKeepsNpx() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(".npm/_cacache/content")
        try f.write(".npm/_npx/abc/node_modules/tool.js")
        let snapshot = await ScanEngine(probes: BuiltInProbes.all(), environment: f.env).scan()
        let npm = try #require(snapshot.items.first { $0.id == "npm-cache" })
        #expect(try await f.clean(npm).deletedCount == 1)
        #expect(f.exists(".npm/_npx/abc/node_modules/tool.js"))
        #expect(throws: PathValidationError.self) {
            try PathValidator(environment: f.env).validate(f.env.homePath(".npm"))
        }
    }

    @Test("A tool cache is skipped while a process runs from it")
    func uvInUse() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.write(".cache/uv/archive-v0/x/bin/python")
        try f.write(".cache/pip/wheel")
        let items = try await HomeDotCacheProbe().run(walker: DirectoryWalker(), environment: f.env)
        let item = try #require(items.first)
        let lines = ["\(f.env.homePath(".cache/uv"))/archive-v0/x/bin/python server.py"]

        #expect(RunningAppDetector().detectConflicts(for: items, runningBundleIDs: [], commandLines: lines)
            .map(\.displayName) == ["uv"])
        let summary = try await f.clean(item, commandLines: lines)
        #expect((summary.deletedCount, summary.skippedCount) == (1, 1))
        #expect(f.exists(".cache/uv/archive-v0/x/bin/python"))
    }

    @Test("In-use matching respects folder boundaries")
    func inUseBoundaries() {
        #expect(PathsInUse.contains("/h/.cache/uv", commandLines: ["node /h/.cache/uv/x"]))
        #expect(PathsInUse.contains("/h/v/2.1", commandLines: ["/h/v/2.1"]))
        #expect(!PathsInUse.contains("/h/.cache/uv", commandLines: ["/h/.cache/uvx/tool"]))
        #expect(PathsInUse.contains("/h/.cache/uv", commandLines: ["/h/.cache/uvx/tool --dir=/h/.cache/uv/a"]))
    }

    @Test("Live process listing sees this test process")
    func liveListing() throws {
        let sleeper = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-sleep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sleeper, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sleeper) }
        let script = sleeper.appendingPathComponent("tool.sh")
        try "sleep 20; exit 0\n".write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        try process.run()
        defer { process.terminate() }
        #expect(PathsInUse.contains(PathValidator.normalize(sleeper.path), commandLines: PathsInUse.liveCommandLines()))
    }

    @Test("IDE Local History and shared vendor folders are never offered or removable")
    func ideHistory() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let caches = "Library/Caches"
        try f.write("\(caches)/JetBrains/IntelliJIdea2026.2/LocalHistory/changes.dat")
        try f.write("\(caches)/Google/AndroidStudio2025.1/LocalHistory/changes.dat")
        try f.write("\(caches)/Google/Chrome/data")
        try f.write("\(caches)/Google/Chrome Beta/data")
        try f.write("\(caches)/com.example.app/data")

        let item = try #require(await OtherUserCachesProbe().run(walker: DirectoryWalker(), environment: f.env).first)
        #expect(Set(item.children.map(\.title)) == ["Chrome Beta", "app"])
        #expect(item.children.first { $0.title == "Chrome Beta" }?.bundleIdentifierHint == "com.google.Chrome.beta")

        let validator = PathValidator(environment: f.env, selfBundlePath: nil)
        for refused in ["JetBrains", "JetBrains/IntelliJIdea2026.2", "Google", "Google/AndroidStudio2025.1"] {
            #expect(throws: PathValidationError.self) { try validator.validate(f.env.homePath("\(caches)/\(refused)")) }
        }
        _ = try validator.validate(f.env.homePath("\(caches)/Google/Chrome Beta"))
    }

    @Test("A folder merely named Cache is not a Chromium cache")
    func ambiguousCacheNames() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let support = "Library/Application Support"
        try f.write("\(support)/Civ/Cache/DebugGameplay.sqlite")
        try f.write("\(support)/Modern/Cache/Cache_Data/f_1")
        try f.write("\(support)/Steam/ShaderCache/data_0")
        try f.write("\(support)/Editor/CachedData/x")
        try f.write("\(support)/Editor/GPUCache/x")

        let found = try AppSupportCacheRules.findMatchedDirectories(in: f.env, tier: .safe).map(\.path)
        #expect(Set(found) == Set(["Modern/Cache", "Steam/ShaderCache", "Editor/CachedData", "Editor/GPUCache"]
            .map { f.env.homePath("\(support)/\($0)") }))
        #expect(!AppSupportCacheRules.isRemovableSafeCache(f.env.homePath("\(support)/Civ/Cache"), environment: f.env))
    }

    @Test("Agent worktrees are scanned for idle build folders; other hidden folders are not")
    func worktrees() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        for project in [".t3/worktrees/app/one", ".secret/app"] {
            try f.write("\(project)/package.json")
            try f.age("\(project)/package.json", days: 30)
            try f.write("\(project)/node_modules/a.js")
        }
        let probe = ProjectArtifactsProbe(userFolders: { [f.env.homePath(".secret")] })
        let item = try #require(await probe.run(walker: DirectoryWalker(), environment: f.env).first)
        let expected = f.env.homePath(".t3/worktrees/app/one/node_modules")
        #expect(item.children.map(\.path) == [expected])

        let roots = ProjectArtifactRules.scanRoots(userFolders: [], environment: f.env)
        let validator = PathValidator(environment: f.env, selfBundlePath: nil)
            .addingProjectArtifactTargets([expected, f.env.homePath(".t3/worktrees/app/one")], scanRoots: roots)
        _ = try validator.validate(expected)
        #expect(throws: PathValidationError.self) { try validator.validate(f.env.homePath(".t3/worktrees/app/one")) }
    }

    @Test("Trashed space is not reported as freed")
    func freedSummary() {
        func run(_ outcomes: [(ReclaimDisposition, Int64)]) -> ReclaimRunSummary {
            ReclaimRunSummary(startedAt: Date(), finishedAt: Date(), outcomes: outcomes.map {
                ReclaimTargetOutcome(itemID: "i", itemTitle: "i", path: "/x", risk: .review, disposition: $0.0, bytesFreed: $0.1)
            })
        }
        let mixed = run([(.deleted, 2_000_000_000), (.trashed, 1_000_000_000)])
        #expect(mixed.bytesFreedNow == 2_000_000_000)
        #expect(mixed.bytesMovedToTrash == 1_000_000_000)
        #expect(mixed.freedSummary?.hasSuffix("in Trash") == true)
        #expect(run([(.trashed, 5_000)]).freedSummary?.hasPrefix("Moved") == true)
        #expect(run([(.skipped, 0)]).freedSummary == nil)
    }
}
