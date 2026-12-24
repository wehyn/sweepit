import Foundation
import Testing
@testable import SweepitCore

private final class RecordedPaths: @unchecked Sendable {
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

private struct CacheFixture {
    let root: URL
    let home: URL
    let systemRoot: URL
    let outside: URL
    let fakeTrash: URL
    let now = Date()

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("sweepit-appsupport-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        systemRoot = root.appendingPathComponent("sysroot")
        outside = root.appendingPathComponent("outside")
        fakeTrash = root.appendingPathComponent("trash")
        for dir in [home, systemRoot, outside, fakeTrash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func environment(minimumReportedBytes: Int64 = 1) -> ProbeEnvironment {
        ProbeEnvironment(
            homeDirectory: home.path,
            systemRoot: systemRoot.path,
            now: now,
            minimumReportedBytes: minimumReportedBytes,
            localSnapshotLister: { [] }
        )
    }

    func homePath(_ relative: String) -> String {
        environment().homePath(relative)
    }

    @discardableResult
    func writeHome(_ relative: String, bytes: Int = 8_192) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func writeOutside(_ relative: String, bytes: Int = 8_192) throws -> URL {
        let url = outside.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: bytes).write(to: url)
        return url
    }

    /// Creates a minimal `.app` bundle with `Contents/Info.plist` under fake `/Applications` or `~/Applications`.
    func installFakeApp(
        name: String,
        bundleID: String,
        displayName: String? = nil,
        inUserApplications: Bool = false
    ) throws {
        let base = inUserApplications
            ? home.appendingPathComponent("Applications")
            : systemRoot.appendingPathComponent("Applications")
        let contentsDir = base.appendingPathComponent("\(name).app/Contents")
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": displayName ?? name,
            "CFBundlePackageType": "APPL"
        ]
        if let displayName {
            plist["CFBundleDisplayName"] = displayName
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
    }

    func trashHandler(recording box: RecordedPaths) -> ReclaimEngine.TrashHandler {
        let trashDir = fakeTrash
        return { url in
            let destination = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: destination)
            box.append(url.path)
            return destination
        }
    }
}

@Suite("AppSupportCacheRules & Probes")
struct AppSupportCacheProbeTests {
    @Test("Finds allowlisted Safe caches including nested Partitions grouped per app")
    func findsSafeCachesGroupedPerApp() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }

        try fixture.installFakeApp(name: "T3 Code", bundleID: "com.t3tools.t3code", displayName: "T3 Code")
        try fixture.installFakeApp(name: "Grok Bot", bundleID: "ai.x.grokbot", displayName: "Grok Bot")

        // Cursor with multiple cache types + sensitive siblings that must NEVER be matched
        try fixture.writeHome("Library/Application Support/Cursor/Cache/data.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/Cursor/Code Cache/js/v8.bin", bytes: 24_576)
        try fixture.writeHome("Library/Application Support/Cursor/GPUCache/shader.bin", bytes: 8_192)
        try fixture.writeHome("Library/Application Support/Cursor/GrShaderCache/gr.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/DawnCache/dawn.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/DawnGraphiteCache/dg.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/DawnWebGPUCache/dw.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/GraphiteDawnCache/gd.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/ShaderCache/sc.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/CachedData/cd.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/Cache.noindex/cn.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/component_crx_cache/crx.bin", bytes: 4_096)
        try fixture.writeHome("Library/Application Support/Cursor/Local Storage/leveldb/000001.ldb", bytes: 65_536)
        try fixture.writeHome("Library/Application Support/Cursor/IndexedDB/data.db", bytes: 65_536)
        try fixture.writeHome("Library/Application Support/Cursor/Cookies/cookies.sqlite", bytes: 32_768)

        // Nested partition caches (depth 3 below TopLevelApp)
        try fixture.writeHome(
            "Library/Application Support/t3code-v2/Partitions/t3code-preview-1234567890abcdef/Code Cache/entry.bin",
            bytes: 32_768
        )
        // Depth 4 below TopLevelApp (Steam-style)
        try fixture.writeHome(
            "Library/Application Support/Steam/config/htmlcache/Default/Cache/Cache_Data/steam.bin",
            bytes: 16_384
        )
        // Installed Electron app matched via /Applications Info.plist
        try fixture.writeHome("Library/Application Support/Grok Bot/GPUCache/gpu.bin", bytes: 12_288)
        // Direct bundle-ID folder
        try fixture.writeHome("Library/Application Support/net.imput.helium/Cache/Cache_Data/blob.bin", bytes: 12_288)

        let env = fixture.environment()
        let items = try await AppSupportCachesProbe().run(walker: DirectoryWalker(), environment: env)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        let cursor = try #require(byID["app-support-cache::Cursor"])
        #expect(cursor.risk == .safe)
        #expect(cursor.category == .caches)
        #expect(cursor.title == "Cursor cache")
        #expect(cursor.bundleIdentifierHint == "com.todesktop.230313mzl4w4u92")
        #expect(cursor.children.count == 12)
        #expect(cursor.children.allSatisfy { $0.bundleIdentifierHint == "com.todesktop.230313mzl4w4u92" })
        #expect(!cursor.targetPaths.contains { $0.contains("Local Storage") || $0.contains("IndexedDB") || $0.contains("Cookies") })

        let t3code = try #require(byID["app-support-cache::t3code-v2"])
        #expect(t3code.title == "T3 Code cache")
        #expect(t3code.bundleIdentifierHint == "com.t3tools.t3code")
        #expect(t3code.children.count == 1)
        #expect(t3code.children[0].title == "Partitions/t3code-preview-…/Code Cache")

        let grok = try #require(byID["app-support-cache::Grok Bot"])
        #expect(grok.title == "Grok Bot cache")
        #expect(grok.bundleIdentifierHint == "ai.x.grokbot")

        let helium = try #require(byID["app-support-cache::net.imput.helium"])
        #expect(helium.title == "Helium cache")
        #expect(helium.bundleIdentifierHint == "net.imput.helium")

        let steam = try #require(byID["app-support-cache::Steam"])
        #expect(steam.bundleIdentifierHint == "com.valvesoftware.steam")
        #expect(steam.children[0].title == "config/htmlcache/Default/Cache")
    }

    @Test("Finds Service Worker folders as Review and does not double-count nested folders in Safe caches")
    func serviceWorkersIsolatedFromSafeCaches() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }

        // Service Worker containing a nested "Cache" and "CacheStorage" folder
        try fixture.writeHome(
            "Library/Application Support/Codex/Default/Partitions/codex-browser-app/Service Worker/CacheStorage/blob.bin",
            bytes: 32_768
        )
        try fixture.writeHome(
            "Library/Application Support/Codex/Default/Partitions/codex-browser-app/Service Worker/Cache/nested.bin",
            bytes: 16_384
        )
        try fixture.writeHome("Library/Application Support/Notion/Service Worker/ScriptCache/sw.js", bytes: 12_288)
        // Regular Safe cache inside Notion alongside Service Worker
        try fixture.writeHome("Library/Application Support/Notion/Code Cache/code.bin", bytes: 8_192)

        let env = fixture.environment()
        let safeItems = try await AppSupportCachesProbe().run(walker: DirectoryWalker(), environment: env)
        let swItems = try await AppSupportServiceWorkersProbe().run(walker: DirectoryWalker(), environment: env)

        // Safe probe must NOT include Codex's nested Service Worker/Cache
        #expect(!safeItems.contains { $0.id == "app-support-cache::Codex" })
        let notionSafe = try #require(safeItems.first { $0.id == "app-support-cache::Notion" })
        #expect(notionSafe.targetPaths == [fixture.homePath("Library/Application Support/Notion/Code Cache")])

        // Review probe reports both Service Worker folders cleanly
        #expect(swItems.count == 1)
        let sw = swItems[0]
        #expect(sw.id == AppSupportServiceWorkersProbe.itemID)
        #expect(sw.risk == .review)
        #expect(sw.category == .caches)
        #expect(sw.children.count == 2)
        #expect(sw.subtitle.contains("2 apps"))

        let paths = Set(sw.children.map(\.path))
        #expect(paths == [
            fixture.homePath("Library/Application Support/Codex/Default/Partitions/codex-browser-app/Service Worker"),
            fixture.homePath("Library/Application Support/Notion/Service Worker")
        ])
        #expect(sw.children.first { $0.path.contains("Codex") }?.bundleIdentifierHint == "com.openai.codex")
        #expect(sw.children.first { $0.path.contains("Notion") }?.bundleIdentifierHint == "notion.id")
    }

    @Test("Excludes discord/Cache, Apple/system folders, symlinks, hidden dirs, and depth > 6")
    func excludesDedicatedSystemSymlinksHiddenAndTooDeep() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default

        // Dedicated probe overlap: discord/Cache must be skipped, while discord/Code Cache is allowed
        try fixture.writeHome("Library/Application Support/discord/Cache/dc.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/discord/Code Cache/js.bin", bytes: 8_192)

        // Excluded Apple/system folders
        try fixture.writeHome("Library/Application Support/MobileSync/Cache/m.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/CloudDocs/Cache/c.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/AddressBook/Cache/a.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/com.apple.spotlight/Cache/s.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/iCloud/Service Worker/sw.bin", bytes: 16_384)

        // Hidden directories
        try fixture.writeHome("Library/Application Support/.hidden-app/Cache/h.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/Notion/.hidden/Cache/h.bin", bytes: 16_384)

        // Depth boundary: depth 6 allowed, depth 7 refused
        try fixture.writeHome("Library/Application Support/DepthApp/a/b/c/d/e/Cache/Cache_Data/ok.bin", bytes: 8_192)
        try fixture.writeHome("Library/Application Support/TooDeepApp/a/b/c/d/e/f/Cache/Cache_Data/no.bin", bytes: 8_192)

        // Symlinked app folder & symlinked Cache folder
        try fixture.writeOutside("linked-app/Cache/secret.bin", bytes: 32_768)
        try fm.createDirectory(atPath: fixture.homePath("Library/Application Support/RealApp"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: fixture.homePath("Library/Application Support/LinkedApp"),
            withDestinationPath: fixture.outside.appendingPathComponent("linked-app").path
        )
        try fm.createSymbolicLink(
            atPath: fixture.homePath("Library/Application Support/RealApp/Cache"),
            withDestinationPath: fixture.outside.appendingPathComponent("linked-app/Cache").path
        )

        let env = fixture.environment()
        let safeItems = try await AppSupportCachesProbe().run(walker: DirectoryWalker(), environment: env)
        let swItems = try await AppSupportServiceWorkersProbe().run(walker: DirectoryWalker(), environment: env)
        let byID = Dictionary(uniqueKeysWithValues: safeItems.map { ($0.id, $0) })

        #expect(swItems.isEmpty)
        #expect(Set(byID.keys) == ["app-support-cache::discord", "app-support-cache::DepthApp"])

        let discord = try #require(byID["app-support-cache::discord"])
        #expect(discord.targetPaths == [fixture.homePath("Library/Application Support/discord/Code Cache")])

        // Confirm zero double-counting with the dedicated discord-cache probe
        let fullSnapshot = await ScanEngine(
            probes: [
                DirectoryProbe(
                    id: "discord-cache",
                    title: "Discord cache",
                    baseNote: "Rebuilds on launch",
                    relativePath: "Library/Application Support/discord/Cache",
                    risk: .safe,
                    category: .caches,
                    iconHint: .discord
                ),
                AppSupportCachesProbe()
            ],
            environment: env
        ).scan()
        let allPaths = fullSnapshot.items.flatMap(\.targetPaths)
        #expect(allPaths.count == Set(allPaths).count)
    }

    @Test("LargeManagedDataProbe reports Claude vm_bundles as Manual and honors threshold")
    func largeManagedDataProbe() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }

        try fixture.writeHome("Library/Application Support/Claude/vm_bundles/rootfs.img", bytes: 32_768)

        // In test env (minimumReportedBytes: 1), reports as Manual
        let items = try await LargeManagedDataProbe().run(
            walker: DirectoryWalker(),
            environment: fixture.environment(minimumReportedBytes: 1)
        )
        #expect(items.count == 1)
        let vm = items[0]
        #expect(vm.id == LargeManagedDataProbe.itemID)
        #expect(vm.risk == .manual)
        #expect(vm.category == .system)
        #expect(vm.title == "Claude VM images")
        #expect(vm.bytes >= 32_768)
        #expect(vm.targetPaths == [fixture.homePath("Library/Application Support/Claude/vm_bundles")])
        #expect(!vm.isSelectable)

        // With live-scale threshold (100 MB), a 32 KB bundle is NOT reported
        let skipped = try await LargeManagedDataProbe(minimumBytes: 100_000_000).run(
            walker: DirectoryWalker(),
            environment: fixture.environment(minimumReportedBytes: 1_000_000)
        )
        #expect(skipped.isEmpty)
    }
}

@Suite("HomeCacheRules & HomeDotCacheProbe")
struct HomeDotCacheProbeTests {
    @Test("Splits ~/.cache into Safe tool caches and Review models/runtimes, ignoring hidden files and symlinks")
    func splitsSafeAndReviewIgnoringHiddenAndSymlinks() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default

        // Safe allowlisted caches
        try fixture.writeHome(".cache/uv/archive/wheel.whl", bytes: 24_576)
        try fixture.writeHome(".cache/pip/http/pkg.tar.gz", bytes: 12_288)
        try fixture.writeHome(".cache/gh/state.json", bytes: 8_192)
        try fixture.writeHome(".cache/prisma/engine.bin", bytes: 16_384)

        // Review caches (models, runtimes, unknown)
        try fixture.writeHome(".cache/huggingface/hub/model.safetensors", bytes: 65_536)
        try fixture.writeHome(".cache/codex-runtimes/node/bin", bytes: 32_768)
        try fixture.writeHome(".cache/datos-embed/weights.bin", bytes: 16_384)

        // Must be ignored: hidden files, hidden dirs, regular files, symlinks
        try fixture.writeHome(".cache/.DS_Store", bytes: 4_096)
        try fixture.writeHome(".cache/.hidden-tool/a.bin", bytes: 16_384)
        try fixture.writeHome(".cache/stray-file.txt", bytes: 16_384)
        try fixture.writeOutside("linked-cache/huge.bin", bytes: 65_536)
        try fm.createSymbolicLink(
            atPath: fixture.homePath(".cache/linked-uv"),
            withDestinationPath: fixture.outside.appendingPathComponent("linked-cache").path
        )

        let env = fixture.environment()
        let items = try await HomeDotCacheProbe().run(walker: DirectoryWalker(), environment: env)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        let safe = try #require(byID[HomeDotCacheProbe.safeItemID])
        #expect(safe.risk == .safe)
        #expect(safe.category == .developer)
        #expect(safe.iconHint == .terminal)
        #expect(Set(safe.children.map(\.title)) == ["uv", "pip", "gh", "prisma"])

        let review = try #require(byID[HomeDotCacheProbe.reviewItemID])
        #expect(review.risk == .review)
        #expect(review.category == .developer)
        #expect(review.iconHint == .folder)
        #expect(Set(review.children.map(\.title)) == ["huggingface", "codex-runtimes", "datos-embed"])

        // Rule-level checks
        #expect(HomeCacheRules.classify(entryName: ".DS_Store") == nil)
        #expect(HomeCacheRules.classify(path: fixture.homePath(".cache"), environment: env) == nil)
        #expect(HomeCacheRules.classify(path: fixture.homePath(".cache/uv"), environment: env) == .safe)
        #expect(HomeCacheRules.classify(path: fixture.homePath(".cache/huggingface"), environment: env) == .review)
        #expect(HomeCacheRules.classify(path: fixture.homePath(".cache/linked-uv"), environment: env) == nil)
        #expect(HomeCacheRules.classify(path: fixture.homePath(".cache/stray-file.txt"), environment: env) == nil)
    }
}

@Suite("Application Support & ~/.cache Validation and Reclaim Safety")
struct AppSupportAndHomeCacheSafetyTests {
    private func expectRefused(
        _ validator: PathValidator,
        _ path: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try validator.validate(path)
            Issue.record("Expected refusal for \(path)", sourceLocation: sourceLocation)
        } catch {
            // Refused, as required.
        }
    }

    @Test("PathValidator refuses all neighbouring sensitive Application Support folders even when a cache is scoped")
    func refusesSensitiveSiblingsInApplicationSupport() throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }

        let env = fixture.environment()
        let safeCache = fixture.homePath("Library/Application Support/Cursor/Code Cache")
        let swCache = fixture.homePath("Library/Application Support/Cursor/Service Worker")

        try fixture.writeHome("Library/Application Support/Cursor/Code Cache/entry.bin")
        try fixture.writeHome("Library/Application Support/Cursor/Service Worker/sw.bin")
        try fixture.writeHome("Library/Application Support/Cursor/Local Storage/db.ldb")
        try fixture.writeHome("Library/Application Support/Cursor/IndexedDB/data.db")
        try fixture.writeHome("Library/Application Support/Cursor/Cookies/cookies.db")
        try fixture.writeHome("Library/Application Support/Cursor/Session Storage/session.ldb")
        try fixture.writeHome("Library/Application Support/Cursor/databases/main.sqlite")
        try fixture.writeHome("Library/Application Support/Cursor/Preferences/prefs.json")
        try fixture.writeHome("Library/Application Support/Claude/vm_bundles/vm.img")
        try fixture.writeHome("Library/Application Support/MobileSync/Cache/x.bin")

        let forbiddenCandidates = [
            fixture.homePath("Library/Application Support"),
            fixture.homePath("Library/Application Support/Cursor"),
            fixture.homePath("Library/Application Support/Cursor/Local Storage"),
            fixture.homePath("Library/Application Support/Cursor/IndexedDB"),
            fixture.homePath("Library/Application Support/Cursor/Cookies"),
            fixture.homePath("Library/Application Support/Cursor/Session Storage"),
            fixture.homePath("Library/Application Support/Cursor/databases"),
            fixture.homePath("Library/Application Support/Cursor/Preferences"),
            fixture.homePath("Library/Application Support/Claude/vm_bundles"),
            fixture.homePath("Library/Application Support/MobileSync/Cache"),
            fixture.homePath("Library/Application Support/Cursor/Code Cache/entry.bin")
        ]

        // Attempt to add BOTH valid caches and every forbidden path to the validator.
        let validator = PathValidator(environment: env, selfBundlePath: nil)
            .addingAppSupportCacheTargets([safeCache, swCache] + forbiddenCandidates)

        // Valid caches are accepted at depth 0, preserveContainer == false.
        let validatedSafe = try validator.validate(safeCache, expectedKind: .directory)
        #expect(validatedSafe.path == safeCache)
        #expect(!validatedSafe.preserveContainer)

        let validatedSW = try validator.validate(swCache, expectedKind: .directory)
        #expect(validatedSW.path == swCache)
        #expect(!validatedSW.preserveContainer)

        // Every single sensitive sibling, parent, and child-of-cache MUST be refused.
        for forbidden in forbiddenCandidates {
            expectRefused(validator, forbidden)
        }

        // Plain default validator never allows Application Support caches without explicit scoping.
        let defaultValidator = PathValidator(environment: env, selfBundlePath: nil)
        expectRefused(defaultValidator, safeCache)
        expectRefused(defaultValidator, swCache)
    }

    @Test("PathValidator protects ~/.cache itself while allowing top-level children and blocking deeper paths")
    func validatesHomeDotCacheBoundaries() throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }

        try fixture.writeHome(".cache/uv/pkg.whl")
        try fixture.writeHome(".cache/huggingface/hub/weights.bin")

        let env = fixture.environment()
        let validator = PathValidator(environment: env, selfBundlePath: nil)

        // ~/.cache itself is protected
        #expect(throws: PathValidationError.protectedPath(fixture.homePath(".cache"))) {
            try validator.validate(fixture.homePath(".cache"))
        }

        // Direct children are accepted
        let uvTarget = try validator.validate(fixture.homePath(".cache/uv"), expectedKind: .directory)
        #expect(uvTarget.path == fixture.homePath(".cache/uv"))
        #expect(!uvTarget.preserveContainer)

        let hfTarget = try validator.validate(fixture.homePath(".cache/huggingface"), expectedKind: .directory)
        #expect(hfTarget.path == fixture.homePath(".cache/huggingface"))
        #expect(!hfTarget.preserveContainer)

        // Deeper nested paths exceed maxDepthFromRoot: 1
        #expect(throws: PathValidationError.outOfAllowedScope(fixture.homePath(".cache/huggingface/hub"))) {
            try validator.validate(fixture.homePath(".cache/huggingface/hub"))
        }
    }

    @Test("PathValidator refuses symlinks and symlinked parents escaping Application Support or ~/.cache")
    func refusesSymlinksAndSymlinkedParents() throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default

        try fixture.writeOutside("escape/Cache/data.bin")
        try fixture.writeOutside("escape-cache/pkg.whl")

        try fm.createDirectory(atPath: fixture.homePath("Library/Application Support/LegitApp"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: fixture.homePath(".cache"), withIntermediateDirectories: true)

        // Symlinked cache folder inside real app folder
        let symlinkCache = fixture.homePath("Library/Application Support/LegitApp/Cache")
        try fm.createSymbolicLink(
            atPath: symlinkCache,
            withDestinationPath: fixture.outside.appendingPathComponent("escape/Cache").path
        )

        // Symlinked app folder containing real Cache folder
        let symlinkApp = fixture.homePath("Library/Application Support/LinkedApp")
        try fm.createSymbolicLink(
            atPath: symlinkApp,
            withDestinationPath: fixture.outside.appendingPathComponent("escape").path
        )
        let cacheUnderSymlinkApp = "\(symlinkApp)/Cache"

        // Symlinked entry inside ~/.cache
        let symlinkDotCacheEntry = fixture.homePath(".cache/uv")
        try fm.createSymbolicLink(
            atPath: symlinkDotCacheEntry,
            withDestinationPath: fixture.outside.appendingPathComponent("escape-cache").path
        )

        let env = fixture.environment()
        let validator = PathValidator(environment: env, selfBundlePath: nil)
            .addingAppSupportCacheTargets([symlinkCache, cacheUnderSymlinkApp])

        #expect(!AppSupportCacheRules.isRemovableSafeCache(symlinkCache, environment: env))
        #expect(!AppSupportCacheRules.isRemovableSafeCache(cacheUnderSymlinkApp, environment: env))
        expectRefused(validator, symlinkCache)
        expectRefused(validator, cacheUnderSymlinkApp)

        #expect(throws: PathValidationError.symlinkNotAllowed(symlinkDotCacheEntry)) {
            try validator.validate(symlinkDotCacheEntry)
        }

        // Symlinked ~/.cache parent itself
        try fm.removeItem(atPath: fixture.homePath(".cache"))
        try fm.createSymbolicLink(
            atPath: fixture.homePath(".cache"),
            withDestinationPath: fixture.outside.path
        )
        #expect(throws: PathValidationError.symlinkInParentPath(fixture.homePath(".cache"))) {
            try validator.validate(fixture.homePath(".cache/escape-cache"))
        }
    }

    @Test("ReclaimEngine skips running app caches, trashes Review items, and refuses Manual Claude vm_bundles")
    func reclaimEngineEndToEndSafety() async throws {
        let fixture = try CacheFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default

        // 1. Running app matched by bundle ID (Cursor)
        try fixture.writeHome("Library/Application Support/Cursor/Code Cache/v8.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/Cursor/Local Storage/keep.ldb", bytes: 8_192)

        // 2. Running app matched ONLY by process/localized name fallback (unknown custom Electron app)
        try fixture.writeHome("Library/Application Support/CustomStudio/GPUCache/gpu.bin", bytes: 12_288)

        // 3. Stopped app Safe cache (Notion) + sibling Local Storage
        try fixture.writeHome("Library/Application Support/Notion/Code Cache/code.bin", bytes: 16_384)
        try fixture.writeHome("Library/Application Support/Notion/Local Storage/notes.ldb", bytes: 8_192)

        // 4. Stopped app Review Service Worker (Notion)
        try fixture.writeHome("Library/Application Support/Notion/Service Worker/CacheStorage/sw.bin", bytes: 20_480)

        // 5. ~/.cache Safe (uv) and Review (huggingface)
        try fixture.writeHome(".cache/uv/wheel.whl", bytes: 12_288)
        try fixture.writeHome(".cache/huggingface/model.bin", bytes: 24_576)

        // 6. Manual Claude vm_bundles
        try fixture.writeHome("Library/Application Support/Claude/vm_bundles/linux.img", bytes: 32_768)

        let env = fixture.environment()
        let snapshot = await ScanEngine(
            probes: [
                AppSupportCachesProbe(),
                AppSupportServiceWorkersProbe(),
                HomeDotCacheProbe(),
                LargeManagedDataProbe()
            ],
            environment: env
        ).scan()

        let appSupportTargets = snapshot.items
            .filter {
                $0.id.hasPrefix(AppSupportCachesProbe.itemIDPrefix)
                    || $0.id == AppSupportServiceWorkersProbe.itemID
            }
            .flatMap(\.targetPaths)

        let validator = PathValidator(environment: env, selfBundlePath: nil)
            .addingAppSupportCacheTargets(appSupportTargets)

        let runningBundleIDs: Set<String> = ["com.todesktop.230313mzl4w4u92"]
        let runningAppNames: Set<String> = ["CustomStudio"]

        // Verify conflict detection for UI banner before cleaning
        let conflicts = RunningAppDetector().detectConflicts(
            for: snapshot.items,
            runningBundleIDs: runningBundleIDs,
            runningAppNames: runningAppNames
        )
        #expect(Set(conflicts.map(\.displayName)) == ["Cursor cache", "CustomStudio cache"])

        let trashed = RecordedPaths()
        let engine = ReclaimEngine(
            environment: env,
            pathValidator: validator,
            operationLog: nil,
            runningBundleIDsProvider: { runningBundleIDs },
            runningAppNamesProvider: { runningAppNames },
            trashHandler: fixture.trashHandler(recording: trashed)
        )

        let summary = await engine.reclaim(
            items: snapshot.items,
            options: ReclaimOptions(trashReviewItems: true, skipRunningApps: true)
        )

        let outcomesByPath = Dictionary(uniqueKeysWithValues: summary.outcomes.map { ($0.path, $0) })

        // Running apps were skipped and remain untouched on disk
        #expect(outcomesByPath[fixture.homePath("Library/Application Support/Cursor/Code Cache")]?.disposition == .skipped)
        #expect(outcomesByPath[fixture.homePath("Library/Application Support/CustomStudio/GPUCache")]?.disposition == .skipped)
        #expect(fm.fileExists(atPath: fixture.homePath("Library/Application Support/Cursor/Code Cache/v8.bin")))
        #expect(fm.fileExists(atPath: fixture.homePath("Library/Application Support/CustomStudio/GPUCache/gpu.bin")))

        // Stopped Safe caches were deleted while sibling Local Storage stayed intact
        #expect(outcomesByPath[fixture.homePath("Library/Application Support/Notion/Code Cache")]?.disposition == .deleted)
        #expect(outcomesByPath[fixture.homePath(".cache/uv")]?.disposition == .deleted)
        #expect(!fm.fileExists(atPath: fixture.homePath("Library/Application Support/Notion/Code Cache")))
        #expect(!fm.fileExists(atPath: fixture.homePath(".cache/uv")))
        #expect(fm.fileExists(atPath: fixture.homePath("Library/Application Support/Notion/Local Storage/notes.ldb")))
        #expect(fm.fileExists(atPath: fixture.homePath(".cache")))

        // Review items moved to Trash
        let swPath = fixture.homePath("Library/Application Support/Notion/Service Worker")
        let hfPath = fixture.homePath(".cache/huggingface")
        #expect(outcomesByPath[swPath]?.disposition == .trashed)
        #expect(outcomesByPath[hfPath]?.disposition == .trashed)
        #expect(Set(trashed.all) == [swPath, hfPath])
        #expect(!fm.fileExists(atPath: swPath))
        #expect(!fm.fileExists(atPath: hfPath))

        // Manual Claude vm_bundles was skipped and untouched
        let vmPath = fixture.homePath("Library/Application Support/Claude/vm_bundles")
        #expect(outcomesByPath[vmPath]?.disposition == .skipped)
        #expect(fm.fileExists(atPath: fixture.homePath("Library/Application Support/Claude/vm_bundles/linux.img")))
    }

    @Test("RunningAppDetector matches channel-suffixed running app names like 'T3 Code (Alpha)' to 't3code-v2'")
    func matchesChannelSuffixedRunningAppNames() {
        let childPath = "/Users/example/Library/Application Support/t3code-v2/Code Cache"
        let item = ScanItem(
            id: "\(AppSupportCachesProbe.itemIDPrefix)t3code-v2",
            title: "T3 Code cache",
            subtitle: "1 cache folder",
            risk: .safe,
            category: .caches,
            bytes: 16_384,
            itemCount: 1,
            targetPaths: [childPath],
            children: [
                ScanChildItem(
                    id: "app-support-cache::t3code-v2::\(childPath)",
                    title: "Code Cache",
                    path: childPath,
                    bytes: 16_384
                )
            ],
            iconHint: .cache
        )

        let conflicts = RunningAppDetector().detectConflicts(
            for: [item],
            runningBundleIDs: [],
            runningAppNames: ["T3 Code (Alpha)"]
        )
        #expect(conflicts.count == 1)
        #expect(conflicts.first?.displayName == "T3 Code cache")
        #expect(conflicts.first?.matchedBundleID == "T3 Code (Alpha)")
    }
}
