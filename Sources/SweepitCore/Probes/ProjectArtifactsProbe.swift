import Darwin
import Foundation

/// Rules shared by `ProjectArtifactsProbe` (what to report) and `PathValidator` (what may be removed).
public enum ProjectArtifactRules {
    /// What must sit beside an artifact folder for it to count.
    public enum SiblingGuard: Sendable {
        case unconditional
        /// At least one of these files.
        case anyFile([String])
        /// This file, and a `.gitignore` that lists the folder. For names that often hold checked-in files.
        case gitIgnored(besides: String)
    }

    /// Build-output folder names and the project files that prove them to be output. `build` is also where
    /// electron-builder keeps icons and others keep webpack configs, so there the project must ignore it.
    public static let artifactGuards: [String: SiblingGuard] = [
        "node_modules": .unconditional,
        ".build": .anyFile(["Package.swift"]),
        "target": .anyFile(["Cargo.toml"]),
        "DerivedData": .unconditional,
        ".next": .anyFile(["package.json"]),
        "dist": .anyFile(["package.json"]),
        "build": .gitIgnored(besides: "package.json"),
        "Pods": .anyFile(["Podfile"]),
        ".gradle": .anyFile(["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"])
    ]

    /// Candidate scan roots relative to home. Only the ones that exist are scanned.
    public static let defaultRootRelativePaths = [
        "Developer", "Projects", "Code", "dev", "src", "Documents/GitHub"
    ]

    /// Hidden folders where coding agents keep git worktrees. The only hidden scan roots allowed.
    public static let worktreeRootRelativePaths = [".t3/worktrees", ".codex/worktrees", ".cursor/worktrees"]

    /// Home folders that may never hold a scan root.
    /// Lowercased, because home is normally on a case-insensitive volume.
    static let refusedHomeSubtrees: Set<String> = ["library", "pictures", "movies", "music", "public", "applications"]

    /// A project counts as idle when none of its source files changed for this long.
    public static let idleThreshold: TimeInterval = 14 * 86_400
    /// Directory levels walked below each scan root.
    public static let maxSearchDepth = 8
    /// Files examined per project before giving up and treating it as active.
    public static let maxFilesPerProjectCheck = 50_000

    /// `true` when `name` is an artifact name whose guard is satisfied by regular files in `parent`.
    public static func isArtifact(name: String, inParent parent: String) -> Bool {
        guard let siblingGuard = artifactGuards[name] else { return false }
        switch siblingGuard {
        case .unconditional:
            return true
        case .anyFile(let markers):
            return markers.contains { isRegularFile(POSIXWalk.childPath(parent, $0)) }
        case .gitIgnored(let marker):
            return isRegularFile(POSIXWalk.childPath(parent, marker)) && gitIgnores(name, in: parent)
        }
    }

    private static func isRegularFile(_ path: String) -> Bool {
        guard case let .success(st) = POSIXWalk.lstatEntry(path) else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    /// `true` when `parent/.gitignore` has a plain entry for the folder `name` and no exception (`!`) for it.
    /// Wildcards and other `.gitignore` files are not read; missing one only leaves the folder alone.
    private static func gitIgnores(_ name: String, in parent: String) -> Bool {
        let path = POSIXWalk.childPath(parent, ".gitignore")
        guard isRegularFile(path), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let hasException = lines.contains { line in
            line.hasPrefix("!") && line.dropFirst().split(separator: "/").contains { $0 == name }
        }
        return !hasException && !Set(lines).isDisjoint(with: [name, "/\(name)", "\(name)/", "/\(name)/"])
    }

    /// The folder whose files show whether the project in `projectRoot` is in use: the nearest enclosing git
    /// repository inside `scanRoot`, so a quiet package of a busy monorepo stays active, else the project itself.
    static func activityRoot(for projectRoot: String, scanRoot: String) -> String {
        var current = projectRoot
        while current == scanRoot || current.hasPrefix(scanRoot + "/") {
            if case let .success(st) = POSIXWalk.lstatEntry(POSIXWalk.childPath(current, ".git")),
               [S_IFDIR, S_IFREG].contains(st.st_mode & S_IFMT) {
                return current
            }
            current = (current as NSString).deletingLastPathComponent
        }
        return projectRoot
    }

    /// `true` when nothing in `activityRoot` was worked on lately. Asked again right
    /// before a clean, because a scan can be days old. Unknown activity counts as recent.
    static func isIdle(activityRoot: String, now: Date) throws -> Bool {
        let cutoff = now.addingTimeInterval(-idleThreshold)
        let newest = try ProjectArtifactsProbe.newestSourceModification(in: activityRoot, stopAfter: cutoff)
        return newest.map { $0 <= cutoff } ?? false
    }

    /// Lexical check for a user-chosen scan folder: strictly inside home, not hidden, and not in
    /// ~/Library or the media and Applications folders. Existence is checked at scan time.
    public static func isAcceptableScanRoot(_ path: String, environment: ProbeEnvironment) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let normalized = PathValidator.normalize(path)
        let home = PathValidator.normalize(environment.homeDirectory)
        guard normalized.hasPrefix(home + "/") else { return false }
        if worktreeRootRelativePaths.contains(String(normalized.dropFirst(home.count + 1))) { return true }
        let relative = normalized.dropFirst(home.count + 1).split(separator: "/")
        guard let first = relative.first else { return false }
        if relative.contains(where: { $0.hasPrefix(".") || $0 == ".." }) { return false }
        return !refusedHomeSubtrees.contains(first.lowercased())
    }

    /// Existing default roots plus acceptable user folders, symlink-free, without nested duplicates.
    public static func scanRoots(userFolders: [String], environment: ProbeEnvironment) -> [String] {
        let defaults = (defaultRootRelativePaths + worktreeRootRelativePaths).map { environment.homePath($0) }
        let candidates = (defaults + userFolders)
            .filter { isAcceptableScanRoot($0, environment: environment) }
            .map(PathValidator.normalize)
            .filter { isRealDirectory($0, below: PathValidator.normalize(environment.homeDirectory)) }

        // `~/Code` and `~/code` are normally the same folder.
        var unique: [String] = []
        for path in candidates.sorted() where !unique.contains(where: {
            (path + "/").lowercased().hasPrefix($0.lowercased() + "/")
        }) {
            unique.append(path)
        }
        return unique
    }

    /// Re-checks a reported artifact before `PathValidator` may scope it: inside a scan root,
    /// no hidden or artifact folders on the way down, artifact name and sibling guard satisfied.
    public static func isRemovableArtifact(
        _ path: String,
        scanRoots: [String],
        environment: ProbeEnvironment
    ) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let normalized = PathValidator.normalize(path)
        guard normalized == path else { return false }

        let roots = scanRoots
            .filter { isAcceptableScanRoot($0, environment: environment) }
            .map(PathValidator.normalize)
        guard let root = roots.first(where: { normalized.hasPrefix($0 + "/") }) else { return false }

        // Walk down from the root exactly as the probe does: it never enters hidden or artifact folders.
        let components = normalized.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        guard let name = components.last else { return false }
        var parent = root
        for intermediate in components.dropLast() {
            if intermediate.hasPrefix(".") || isArtifact(name: intermediate, inParent: parent) { return false }
            parent = POSIXWalk.childPath(parent, intermediate)
        }
        return isArtifact(name: name, inParent: parent)
    }

    /// `true` when `path` is a directory and no component from `anchor` down is a symlink.
    static func isRealDirectory(_ path: String, below anchor: String) -> Bool {
        guard path.hasPrefix(anchor + "/") else { return false }
        var current = anchor
        for component in path.dropFirst(anchor.count + 1).split(separator: "/") {
            current += "/" + component
            var st = stat()
            guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        }
        return true
    }
}

/// Finds build output (node_modules, .build, target, DerivedData, .next, dist, build, Pods, .gradle)
/// inside the user's project folders, reporting only projects idle for 14+ days. A project inside a git
/// repository is idle only when the whole repository is.
///
/// Never follows symlinks, never crosses onto another volume, never descends into hidden folders
/// (the hidden artifact names are matched, not entered) or ~/Library. Review tier; always moves
/// to Trash.
public struct ProjectArtifactsProbe: StorageProbe {
    public static let itemID = "project-artifacts"
    public let id = ProjectArtifactsProbe.itemID
    private let userFolders: @Sendable () -> [String]

    public init(userFolders: @escaping @Sendable () -> [String] = { [] }) {
        self.userFolders = userFolders
    }

    struct Found: Equatable {
        let path: String
        let projectRoot: String
        let activityRoot: String
    }

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        let roots = ProjectArtifactRules.scanRoots(userFolders: userFolders(), environment: environment)
        // A folder inside an unreadable one can't be told from a missing one, except by the error.
        for folder in ProjectArtifactRules.defaultRootRelativePaths.map(environment.homePath) + userFolders() {
            if case let .failure(failure) = POSIXWalk.lstatEntry(folder) { walker.report(failure) }
        }
        guard !roots.isEmpty else { return [] }

        let library = environment.homePath("Library")
        var found: [Found] = []
        for root in roots {
            walker.reportIfUnreadable(root)
            found += try Self.findArtifacts(in: root, excluding: library)
        }

        let idleCutoff = environment.now.addingTimeInterval(-ProjectArtifactRules.idleThreshold)
        var activity: [String: Date?] = [:]
        var children: [ScanChildItem] = []
        var seen = Set<String>()
        var permissionErrors = 0

        for artifact in found where seen.insert(artifact.path).inserted {
            try Task.checkCancellation()
            let newest: Date?
            if let cached = activity[artifact.activityRoot] {
                newest = cached
            } else {
                newest = try Self.newestSourceModification(in: artifact.activityRoot, stopAfter: idleCutoff)
                activity[artifact.activityRoot] = newest
            }
            // Unknown activity (no source files, or too many to check) is treated as active.
            guard let newest, newest <= idleCutoff else { continue }

            let summary = try walker.measure(at: artifact.path)
            permissionErrors += summary.permissionErrorCount
            // Packages hard-linked from a store outside this folder free nothing.
            guard summary.reclaimableBytes >= environment.minimumReportedBytes else { continue }

            let project = (artifact.projectRoot as NSString).lastPathComponent
            let name = (artifact.path as NSString).lastPathComponent
            children.append(ScanChildItem(
                id: "\(id)::\(artifact.path)",
                title: "\(project) · \(name)",
                path: artifact.path,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                lastModified: newest
            ))
        }

        guard !children.isEmpty else { return [] }
        children.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.path < rhs.path
        }

        let total = children.reduce(Int64(0)) { $0 + $1.bytes }
        let projectCount = Set(children.map { ($0.path as NSString).deletingLastPathComponent }).count
        let folderLabel = children.count == 1 ? "1 build folder" : "\(children.count) build folders"
        let projectLabel = projectCount == 1 ? "1 idle project" : "\(projectCount) idle projects"
        return [
            ScanItem(
                id: id,
                title: "Project build folders",
                subtitle: "\(folderLabel) in \(projectLabel)",
                risk: .review,
                category: .developer,
                bytes: total,
                itemCount: children.reduce(0) { $0 + $1.itemCount },
                targetPaths: children.map(\.path),
                children: children,
                iconHint: .folder,
                lastModified: children.compactMap(\.lastModified).max(),
                permissionErrorCount: permissionErrors,
                alwaysMovesToTrash: true
            )
        ]
    }

    /// Depth-limited walk of one scan root that records artifact folders without entering them.
    static func findArtifacts(in root: String, excluding library: String) throws -> [Found] {
        guard case let .success(rootStat) = POSIXWalk.lstatEntry(root),
              (rootStat.st_mode & S_IFMT) == S_IFDIR
        else { return [] }
        let device = rootStat.st_dev

        var found: [Found] = []
        var stack: [(String, Int)] = [(root, 0)]
        var visited = 0
        while let (dir, depth) = stack.popLast() {
            visited += 1
            if visited.isMultiple(of: 64) { try Task.checkCancellation() }

            POSIXWalk.forEachStat(in: dir, directoriesOnly: true) { entry in
                guard case let .success(st) = entry.status,
                      (st.st_mode & S_IFMT) == S_IFDIR,   // symlinks and files are skipped
                      st.st_dev == device                 // never cross onto another volume
                else { return }
                let name = entry.name
                let child = entry.path

                if ProjectArtifactRules.isArtifact(name: name, inParent: dir) {
                    found.append(Found(
                        path: child,
                        projectRoot: dir,
                        activityRoot: ProjectArtifactRules.activityRoot(for: dir, scanRoot: root)
                    ))
                    return
                }
                if name.hasPrefix(".") { return }
                if child == library || child.hasPrefix(library + "/") { return }
                if depth + 1 < ProjectArtifactRules.maxSearchDepth {
                    stack.append((child, depth + 1))
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    /// Newest mtime of regular files in `projectRoot`, skipping artifact and hidden folders.
    /// Stops early once a file newer than `stopAfter` shows the project is active.
    /// Returns `nil` when there are no files or the check exceeds its file budget.
    static func newestSourceModification(in projectRoot: String, stopAfter cutoff: Date) throws -> Date? {
        var newest: Date?
        var filesSeen = 0
        var stack: [String] = [projectRoot]
        var exceeded = false

        while let dir = stack.popLast(), !exceeded {
            try Task.checkCancellation()
            POSIXWalk.forEachStat(in: dir) { entry in
                guard !exceeded else { return }
                guard case let .success(st) = entry.status else { return }
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    let name = entry.name
                    if name.hasPrefix(".") || ProjectArtifactRules.isArtifact(name: name, inParent: dir) { return }
                    stack.append(entry.path)
                case S_IFREG:
                    filesSeen += 1
                    if filesSeen > ProjectArtifactRules.maxFilesPerProjectCheck {
                        exceeded = true
                        return
                    }
                    let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    if newest.map({ mtime > $0 }) ?? true { newest = mtime }
                default:
                    return
                }
            }
            if let newest, newest > cutoff { return newest }
        }
        return exceeded ? nil : newest
    }
}
