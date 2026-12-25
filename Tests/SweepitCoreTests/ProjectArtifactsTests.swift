import Foundation
import Testing
@testable import SweepitCore

private let day: TimeInterval = 86_400

private final class PathBox: @unchecked Sendable {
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

private struct ArtifactFixture {
    let root: URL
    let home: URL
    let outside: URL
    let fakeTrash: URL
    let now = Date()

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("sweepit-artifacts-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        outside = root.appendingPathComponent("outside")
        fakeTrash = root.appendingPathComponent("trash")
        for dir in [home, outside, fakeTrash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    var environment: ProbeEnvironment {
        ProbeEnvironment(homeDirectory: home.path, now: now, minimumReportedBytes: 1, localSnapshotLister: { [] })
    }

    func path(_ relative: String) -> String {
        environment.homePath(relative)
    }

    /// Writes a file; `idleDays` sets its mtime that many days in the past.
    func write(_ relative: String, idleDays: Double = 0, under base: URL? = nil) throws {
        let url = (base ?? home).appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4_096).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-idleDays * day)],
            ofItemAtPath: url.path
        )
    }

    /// An idle project with sources, a guard file if given, and one artifact folder.
    func project(_ relative: String, artifact: String, guardFile: String? = nil, idleDays: Double = 30) throws {
        try write("\(relative)/src/main.swift", idleDays: idleDays)
        if let guardFile { try write("\(relative)/\(guardFile)", idleDays: idleDays) }
        // Build output is always fresh; it must not count as activity.
        try write("\(relative)/\(artifact)/output.bin")
    }

    func runProbe(userFolders: [String] = []) async throws -> ScanItem? {
        let probe = ProjectArtifactsProbe(userFolders: { userFolders })
        return try await probe.run(walker: DirectoryWalker(), environment: environment).first
    }

    func trashHandler(recording box: PathBox) -> ReclaimEngine.TrashHandler {
        let trashDir = fakeTrash
        return { url in
            let destination = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: destination)
            box.append(url.path)
            return destination
        }
    }
}

@Suite("ProjectArtifactsProbe")
struct ProjectArtifactsProbeTests {
    @Test("Reports build folders only in projects idle for 14+ days")
    func idleThreshold() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Developer/idle", artifact: "node_modules", idleDays: 20)
        try fixture.project("Developer/active", artifact: "node_modules", idleDays: 3)
        try fixture.project("Developer/borderline", artifact: "Pods", guardFile: "Podfile", idleDays: 13)

        let item = try #require(await fixture.runProbe())
        #expect(item.id == ProjectArtifactsProbe.itemID)
        #expect(item.risk == .review)
        #expect(item.alwaysMovesToTrash)
        #expect(item.children.map(\.path) == [fixture.path("Developer/idle/node_modules")])
        #expect(item.targetPaths == item.children.map(\.path))
    }

    @Test("A hidden source file edit keeps a project active; a fresh artifact does not")
    func activityIgnoresArtifacts() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Projects/web", artifact: ".next", guardFile: "package.json")
        try fixture.write("Projects/web/node_modules/pkg/index.js")
        #expect(try await fixture.runProbe()?.children.count == 2)

        try fixture.write("Projects/web/.env", idleDays: 1)
        #expect(try await fixture.runProbe() == nil)
    }

    @Test("target needs Cargo.toml; dist and build need package.json")
    func siblingGuards() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Code/rusty", artifact: "target", guardFile: "Cargo.toml")
        try fixture.project("Code/javaish", artifact: "target")
        try fixture.project("Code/webapp", artifact: "dist", guardFile: "package.json")
        try fixture.project("Code/cmake", artifact: "build")
        try fixture.project("Code/static", artifact: "dist", guardFile: "Cargo.toml")

        let paths = Set(try #require(await fixture.runProbe()).children.map(\.path))
        #expect(paths == [fixture.path("Code/rusty/target"), fixture.path("Code/webapp/dist")])
    }

    @Test("Skips hidden folders but matches hidden artifact names; skips ~/Library")
    func hiddenDirectories() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("dev/.archive/old", artifact: "node_modules")
        try fixture.project("dev/swiftpkg", artifact: ".build", guardFile: "Package.swift")
        try fixture.project("dev/android", artifact: ".gradle", guardFile: "build.gradle")

        let paths = Set(try #require(await fixture.runProbe()).children.map(\.path))
        #expect(paths == [fixture.path("dev/swiftpkg/.build"), fixture.path("dev/android/.gradle")])

        // ~/Library is never a scan root, even when the user picks it.
        #expect(!ProjectArtifactRules.isAcceptableScanRoot(fixture.path("Library/Developer"), environment: fixture.environment))
        #expect(!ProjectArtifactRules.isAcceptableScanRoot(fixture.path(".config/projects"), environment: fixture.environment))
        #expect(!ProjectArtifactRules.isAcceptableScanRoot(fixture.environment.homeDirectory, environment: fixture.environment))
        #expect(!ProjectArtifactRules.isAcceptableScanRoot("/Volumes/External/code", environment: fixture.environment))
        #expect(ProjectArtifactRules.isAcceptableScanRoot(fixture.path("Work/clients"), environment: fixture.environment))
    }

    @Test("Never follows symlinks: neither a symlinked folder nor a symlinked artifact")
    func symlinksNotFollowed() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default
        // A project outside home, reachable only through a symlink inside ~/Developer.
        try fixture.write("elsewhere/src/a.c", idleDays: 60, under: fixture.outside)
        try fixture.write("elsewhere/node_modules/x.js", under: fixture.outside)
        try fm.createDirectory(atPath: fixture.path("Developer"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: fixture.path("Developer/linked"),
            withDestinationPath: fixture.outside.appendingPathComponent("elsewhere").path
        )
        // A real idle project whose node_modules is itself a symlink to outside data.
        try fixture.write("Developer/app/src/a.c", idleDays: 60)
        try fm.createSymbolicLink(
            atPath: fixture.path("Developer/app/node_modules"),
            withDestinationPath: fixture.outside.appendingPathComponent("elsewhere/node_modules").path
        )
        #expect(try await fixture.runProbe() == nil)

        // A scan root that is itself a symlink is ignored.
        try fm.createSymbolicLink(atPath: fixture.path("Projects"), withDestinationPath: fixture.outside.path)
        #expect(ProjectArtifactRules.scanRoots(userFolders: [], environment: fixture.environment) == [fixture.path("Developer")])
    }

    @Test("Scans user-added folders and de-duplicates nested roots")
    func userFolders() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Documents/GitHub/site", artifact: "node_modules")
        try fixture.project("Work/clients/app", artifact: "DerivedData")

        let roots = ProjectArtifactRules.scanRoots(
            userFolders: [fixture.path("Work"), fixture.path("Work/clients"), fixture.path("Library")],
            environment: fixture.environment
        )
        #expect(roots == [fixture.path("Documents/GitHub"), fixture.path("Work")])

        let item = try #require(await fixture.runProbe(userFolders: [fixture.path("Work")]))
        #expect(Set(item.children.map(\.path)) == [
            fixture.path("Documents/GitHub/site/node_modules"),
            fixture.path("Work/clients/app/DerivedData")
        ])
    }

    @Test("Does not descend into an artifact to find nested ones")
    func noNestedArtifacts() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("src/app", artifact: "node_modules")
        try fixture.write("src/app/node_modules/dep/node_modules/inner.js")
        let item = try #require(await fixture.runProbe())
        #expect(item.children.map(\.path) == [fixture.path("src/app/node_modules")])
    }
}

@Suite("Project artifact validation")
struct ProjectArtifactValidationTests {
    private func validator(_ fixture: ArtifactFixture, _ paths: [String]) -> PathValidator {
        let roots = ProjectArtifactRules.scanRoots(userFolders: [], environment: fixture.environment)
        return PathValidator(environment: fixture.environment, selfBundlePath: nil)
            .addingProjectArtifactTargets(paths, scanRoots: roots)
    }

    private func expectRefused(_ validator: PathValidator, _ path: String, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try validator.validate(path)
            Issue.record("Expected refusal for \(path)", sourceLocation: sourceLocation)
        } catch {
            // Refused, as required.
        }
    }

    @Test("Allows only the exact artifact: sibling src/, the project root and its contents are refused")
    func exactScopeOnly() throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Developer/app", artifact: "node_modules", guardFile: "package.json")
        let artifact = fixture.path("Developer/app/node_modules")
        let validator = validator(fixture, [artifact])

        let target = try validator.validate(artifact, expectedKind: .directory)
        #expect(target.path == artifact)
        #expect(!target.preserveContainer)

        expectRefused(validator, fixture.path("Developer/app/src"))
        expectRefused(validator, fixture.path("Developer/app/src/main.swift"))
        expectRefused(validator, fixture.path("Developer/app"))
        expectRefused(validator, fixture.path("Developer/app/package.json"))
        expectRefused(validator, fixture.path("Developer/app/node_modules/output.bin"))
        expectRefused(validator, fixture.path("Developer"))
        #expect(throws: PathValidationError.outOfAllowedScope(fixture.path("Developer/app/src"))) {
            try validator.validate(fixture.path("Developer/app/src"))
        }
    }

    @Test("Refuses paths the rules don't confirm: missing guard, non-artifact name, outside scan roots, hidden parent")
    func rulesReconfirmed() throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Developer/java", artifact: "target")
        try fixture.project("Developer/app", artifact: "node_modules")
        try fixture.project("Elsewhere/app", artifact: "node_modules")
        try fixture.project("Developer/.hidden/app", artifact: "node_modules")
        try fixture.project("Library/Developer/app", artifact: "node_modules")

        let candidates = [
            fixture.path("Developer/java/target"),
            fixture.path("Developer/app/src"),
            fixture.path("Developer/app"),
            fixture.path("Elsewhere/app/node_modules"),
            fixture.path("Developer/.hidden/app/node_modules"),
            fixture.path("Library/Developer/app/node_modules"),
            fixture.environment.homeDirectory + "/Developer/app/node_modules/../src"
        ]
        let validator = validator(fixture, candidates)
        for path in candidates {
            expectRefused(validator, path)
        }
    }

    @Test("Artifacts inside ~/Documents/GitHub are allowed, but ~/Documents stays protected around them")
    func documentsOverrideIsExact() throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Documents/GitHub/site", artifact: "node_modules")
        let artifact = fixture.path("Documents/GitHub/site/node_modules")
        let validator = validator(fixture, [artifact])

        #expect(try validator.validate(artifact).path == artifact)
        #expect(throws: PathValidationError.protectedPath(fixture.path("Documents/GitHub/site/src"))) {
            try validator.validate(fixture.path("Documents/GitHub/site/src"))
        }
        #expect(throws: PathValidationError.protectedPath(fixture.path("Documents/GitHub/site"))) {
            try validator.validate(fixture.path("Documents/GitHub/site"))
        }
        // The plain default validator never allows it.
        #expect(throws: PathValidationError.self) {
            try PathValidator(environment: fixture.environment, selfBundlePath: nil).validate(artifact)
        }
    }

    @Test("A symlinked artifact is refused even if it was scoped")
    func symlinkedArtifact() throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.write("Developer/app/src/a.c", idleDays: 60)
        try fixture.write("data/keep.txt", under: fixture.outside)
        try FileManager.default.createSymbolicLink(
            atPath: fixture.path("Developer/app/node_modules"),
            withDestinationPath: fixture.outside.appendingPathComponent("data").path
        )
        let artifact = fixture.path("Developer/app/node_modules")
        expectRefused(validator(fixture, [artifact]), artifact)
    }

    @Test("ReclaimEngine moves an artifact to Trash even with Trash review items off, leaving sources intact")
    func engineEndToEnd() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Developer/app", artifact: "node_modules", guardFile: "package.json")
        let item = try #require(await fixture.runProbe())

        let roots = ProjectArtifactRules.scanRoots(userFolders: [], environment: fixture.environment)
        let trashed = PathBox()
        let engine = ReclaimEngine(
            environment: fixture.environment,
            pathValidator: PathValidator(environment: fixture.environment, selfBundlePath: nil)
                .addingProjectArtifactTargets(item.children.map(\.path), scanRoots: roots),
            operationLog: nil,
            trashHandler: fixture.trashHandler(recording: trashed)
        )
        let summary = await engine.reclaim(items: [item], options: ReclaimOptions(trashReviewItems: false))

        #expect(summary.trashedCount == 1)
        #expect(summary.deletedCount == 0)
        #expect(trashed.all == [fixture.path("Developer/app/node_modules")])
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: fixture.path("Developer/app/node_modules")))
        #expect(fm.fileExists(atPath: fixture.path("Developer/app/src/main.swift")))
        #expect(fm.fileExists(atPath: fixture.path("Developer/app/package.json")))
    }

    @Test("A tampered item pointing at the project's src/ is refused by the engine")
    func engineRefusesTamperedChild() async throws {
        let fixture = try ArtifactFixture()
        defer { fixture.cleanup() }
        try fixture.project("Developer/app", artifact: "node_modules")
        let src = fixture.path("Developer/app/src")
        let tampered = ScanItem(
            id: ProjectArtifactsProbe.itemID,
            title: "Project build folders",
            subtitle: "",
            risk: .review,
            category: .developer,
            bytes: 4_096,
            itemCount: 1,
            targetPaths: [src],
            children: [ScanChildItem(id: "\(ProjectArtifactsProbe.itemID)::\(src)", title: "src", path: src, bytes: 4_096)],
            iconHint: .folder,
            alwaysMovesToTrash: true
        )
        let roots = ProjectArtifactRules.scanRoots(userFolders: [], environment: fixture.environment)
        let trashed = PathBox()
        let engine = ReclaimEngine(
            environment: fixture.environment,
            pathValidator: PathValidator(environment: fixture.environment, selfBundlePath: nil)
                .addingProjectArtifactTargets([src], scanRoots: roots),
            operationLog: nil,
            trashHandler: fixture.trashHandler(recording: trashed)
        )
        let summary = await engine.reclaim(items: [tampered])
        #expect(summary.failedCount == 1)
        #expect(trashed.all.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.path("Developer/app/src/main.swift")))
    }
}
