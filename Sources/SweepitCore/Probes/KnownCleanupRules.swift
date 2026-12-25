import Darwin
import Foundation

/// Cleanups that each target one precise, app-specific location. The raw value is the scan item ID.
public enum KnownCleanupKind: String, CaseIterable, Sendable {
    case editorExtensionDownloads = "editor-extension-downloads"
    case abandonedEditorInstalls = "editor-abandoned-installs"
    case googleUpdaterDownloads = "google-updater-downloads"
    case oldClaudeCodeVersions = "claude-code-old-versions"
    case graphicsCaches = "app-graphics-caches"
    case staleAppUpdates = "stale-app-updates"
    case nvmDownloads = "nvm-downloads"
    case browserSiteCaches = "browser-site-caches"
    case unusedNodeVersions = "nvm-unused-node"
}

/// One location a `KnownCleanupKind` may remove right now.
public struct KnownCleanupTarget: Equatable, Sendable {
    public let path: String
    public let title: String
    public let bundleIDHint: String?
    public let entryKind: FileEntryKind
    /// `true` empties the folder but keeps it; `false` removes the entry itself.
    public let clearsInPlace: Bool

    init(
        path: String,
        title: String,
        bundleIDHint: String? = nil,
        entryKind: FileEntryKind = .directory,
        clearsInPlace: Bool = false
    ) {
        self.path = path
        self.title = title
        self.bundleIDHint = bundleIDHint
        self.entryKind = entryKind
        self.clearsInPlace = clearsInPlace
    }
}

/// Finds the targets of every `KnownCleanupKind`. `KnownCleanupProbe` reports what this returns, and
/// `PathValidator.addingKnownCleanupTargets` runs it again before a clean, so a path that no longer
/// qualifies (a version that became current, an install that got registered) is refused.
public enum KnownCleanupRules {
    /// An unregistered editor extension folder must be untouched this long to count as abandoned.
    static let abandonedInstallAge: TimeInterval = 7 * 86_400

    /// - Parameters:
    ///   - appResolver: reused when given, so a scan reads the installed apps only once.
    ///   - walker: told about folders that can't be read.
    public static func targets(
        for kind: KnownCleanupKind,
        environment: ProbeEnvironment,
        appResolver: AppSupportAppResolver? = nil,
        walker: DirectoryWalker = DirectoryWalker()
    ) -> [KnownCleanupTarget] {
        switch kind {
        case .editorExtensionDownloads: editorExtensionDownloads(environment, walker)
        case .abandonedEditorInstalls: abandonedEditorInstalls(environment, walker)
        case .googleUpdaterDownloads: googleUpdaterDownloads(environment, walker)
        case .oldClaudeCodeVersions: oldClaudeCodeVersions(environment, walker)
        case .graphicsCaches: graphicsCaches(environment, walker)
        case .staleAppUpdates: staleAppUpdates(environment, appResolver, walker)
        case .nvmDownloads: nvmDownloads(environment, walker)
        case .browserSiteCaches: browserSiteCaches(environment, walker)
        case .unusedNodeVersions: unusedNodeVersions(environment, walker)
        }
    }

    // MARK: - Editors

    private static let editors: [(supportFolder: String, name: String, bundleID: String)] = [
        ("Code", "Visual Studio Code", "com.microsoft.VSCode"),
        ("Code - Insiders", "VS Code Insiders", "com.microsoft.VSCodeInsiders"),
        ("VSCodium", "VSCodium", "com.vscodium"),
        ("Cursor", "Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Windsurf", "Windsurf", "com.exafunction.windsurf")
    ]

    private static func editorExtensionDownloads(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        editors.compactMap { editor in
            let path = environment.homePath("Library/Application Support/\(editor.supportFolder)/CachedExtensionVSIXs")
            guard isRealDirectory(path, environment, walker) else { return nil }
            return KnownCleanupTarget(
                path: path, title: editor.name, bundleIDHint: editor.bundleID, clearsInPlace: true
            )
        }
    }

    /// `.<uuid>` staging folders an interrupted extension install left behind.
    private static func abandonedEditorInstalls(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let roots = [
            (".vscode/extensions", "Visual Studio Code", "com.microsoft.VSCode"),
            (".cursor/extensions", "Cursor", "com.todesktop.230313mzl4w4u92")
        ]
        let cutoff = environment.now.addingTimeInterval(-abandonedInstallAge)
        return roots.flatMap { relative, name, bundleID -> [KnownCleanupTarget] in
            let root = environment.homePath(relative)
            walker.reportIfUnreadable(root)
            // Without a readable registry there is no way to tell what is in use.
            guard isRealDirectory(root, environment, walker),
                  let registry = readText(POSIXWalk.childPath(root, "extensions.json"))
            else { return [] }

            return entries(of: root, walker).compactMap { entry in
                guard entry.hasPrefix("."), UUID(uuidString: String(entry.dropFirst())) != nil,
                      !registry.contains(entry)
                else { return nil }
                let path = POSIXWalk.childPath(root, entry)
                guard case let .success(st) = POSIXWalk.lstatEntry(path),
                      (st.st_mode & S_IFMT) == S_IFDIR,
                      Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) < cutoff
                else { return nil }
                return KnownCleanupTarget(path: path, title: "\(name) · unfinished install", bundleIDHint: bundleID)
            }
        }
    }

    // MARK: - Updaters

    static let googleUpdaterRelativePath = "Library/Application Support/Google/GoogleUpdater"

    private static func googleUpdaterDownloads(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let path = environment.homePath("\(googleUpdaterRelativePath)/crx_cache")
        guard isRealDirectory(path, environment, walker) else { return [] }
        return [KnownCleanupTarget(path: path, title: "Google Updater", clearsInPlace: true)]
    }

    /// electron-updater downloads (`<name>-updater/pending`) older than the installed app.
    private static func staleAppUpdates(
        _ environment: ProbeEnvironment,
        _ appResolver: AppSupportAppResolver?,
        _ walker: DirectoryWalker
    ) -> [KnownCleanupTarget] {
        let root = environment.homePath("Library/Application Support/Caches")
        guard isRealDirectory(root, environment, walker) else { return [] }
        let folders = entries(of: root, walker).filter { $0.hasSuffix("-updater") && !$0.hasPrefix(".") }
        guard !folders.isEmpty else { return [] }

        let resolver = appResolver ?? AppSupportAppResolver(environment: environment)
        return folders.compactMap { folder in
            let pending = "\(root)/\(folder)/pending"
            let app = resolver.resolve(folderName: String(folder.dropLast("-updater".count)))
            guard isRealDirectory(pending, environment, walker),
                  let bundlePath = app.appBundlePath,
                  let info = AppInventoryScanner.readInfoPlist(bundlePath: bundlePath),
                  let installed = (info["CFBundleShortVersionString"] as? String).flatMap(version),
                  let update = readText("\(pending)/update-info.json"),
                  let json = try? JSONSerialization.jsonObject(with: Data(update.utf8)) as? [String: Any],
                  let fileName = json["fileName"] as? String,
                  let range = fileName.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression),
                  let downloaded = version(String(fileName[range])),
                  downloaded.lexicographicallyPrecedes(installed)
            else { return nil }
            return KnownCleanupTarget(
                path: pending, title: "\(app.displayName) \(fileName[range])", bundleIDHint: app.bundleID
            )
        }
    }

    /// Claude Code binaries older than the one `~/.local/bin/claude` points at.
    private static func oldClaudeCodeVersions(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let root = environment.homePath(".local/share/claude/versions")
        walker.reportIfUnreadable(root)
        guard isRealDirectory(root, environment, walker),
              let realRoot = PathValidator.resolveRealPath(root),
              let current = PathValidator.resolveRealPath(environment.homePath(".local/bin/claude")),
              (current as NSString).deletingLastPathComponent == realRoot,
              let currentVersion = version((current as NSString).lastPathComponent)
        else { return [] }

        return entries(of: root, walker).compactMap { entry in
            guard let candidate = version(entry), candidate.lexicographicallyPrecedes(currentVersion) else { return nil }
            let path = POSIXWalk.childPath(root, entry)
            guard case let .success(st) = POSIXWalk.lstatEntry(path), (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            return KnownCleanupTarget(path: path, title: "Claude Code \(entry)", entryKind: .file)
        }
    }

    // MARK: - Graphics caches

    private static let graphicsCacheNames: Set<String> = ["com.apple.metal", "com.apple.metalfe", "com.apple.gpuarchiver"]

    /// Compiled GPU shaders macOS keeps per third-party app in the per-user cache folder.
    private static func graphicsCaches(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        guard let root = environment.userCacheDirectory.map(PathValidator.normalize) else { return [] }
        return entries(of: root, walker).flatMap { owner -> [KnownCleanupTarget] in
            guard owner.contains("."), !owner.hasPrefix("."), !owner.lowercased().hasPrefix("com.apple.") else { return [] }
            let ownerPath = POSIXWalk.childPath(root, owner)
            guard isDirectory(ownerPath) else { return [] }
            // Helpers write under "<app id>.helper"; the app's own ID is what shows as running.
            let bundleID = owner.range(of: ".helper", options: .caseInsensitive)
                .map { String(owner[..<$0.lowerBound]) } ?? owner
            return entries(of: ownerPath, walker).filter(graphicsCacheNames.contains).compactMap { name in
                let path = POSIXWalk.childPath(ownerPath, name)
                guard isDirectory(path) else { return nil }
                let kind = name.replacingOccurrences(of: "com.apple.", with: "")
                return KnownCleanupTarget(path: path, title: "\(bundleID) · \(kind)", bundleIDHint: bundleID)
            }
        }
    }

    // MARK: - Browser site caches

    /// Cache API storage in Firefox-family profiles. The site databases beside each `cache` folder
    /// (`idb`, `ls`) hold real data and are never matched.
    private static func browserSiteCaches(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let browsers = [("zen", "Zen", "app.zen-browser.zen"), ("Firefox", "Firefox", "org.mozilla.firefox")]
        return browsers.flatMap { folder, name, bundleID -> [KnownCleanupTarget] in
            let profiles = environment.homePath("Library/Application Support/\(folder)/Profiles")
            guard isRealDirectory(profiles, environment, walker) else { return [] }
            return entries(of: profiles, walker).flatMap { profile -> [KnownCleanupTarget] in
                let storage = "\(profiles)/\(profile)/storage/default"
                guard isRealDirectory(storage, environment, walker) else { return [] }
                return entries(of: storage, walker).compactMap { origin in
                    // Websites only: extension and browser-internal origins stay untouched.
                    guard origin.hasPrefix("https+++") || origin.hasPrefix("http+++") else { return nil }
                    let path = "\(storage)/\(origin)/cache"
                    guard isRealDirectory(path, environment, walker) else { return nil }
                    let host = origin.components(separatedBy: "+++")[1].prefix { $0 != "^" }
                    return KnownCleanupTarget(path: path, title: "\(name) · \(host)", bundleIDHint: bundleID)
                }
            }
        }
    }

    // MARK: - nvm

    private static func nvmDownloads(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let path = environment.homePath(".nvm/.cache")
        guard isRealDirectory(path, environment, walker) else { return [] }
        return [KnownCleanupTarget(path: path, title: "nvm downloads", clearsInPlace: true)]
    }

    /// Node versions no nvm alias resolves to. Nothing is reported unless `default` resolves.
    private static func unusedNodeVersions(_ environment: ProbeEnvironment, _ walker: DirectoryWalker) -> [KnownCleanupTarget] {
        let root = environment.homePath(".nvm/versions/node")
        let aliasRoot = environment.homePath(".nvm/alias")
        guard isRealDirectory(root, environment, walker) else { return [] }
        let installed = entries(of: root, walker)
            .filter { $0.hasPrefix("v") && version($0) != nil && isDirectory(POSIXWalk.childPath(root, $0)) }
            .sorted { version($0)!.lexicographicallyPrecedes(version($1)!) }
        guard let fallback = resolveNode("default", installed: installed, aliasRoot: aliasRoot) else { return [] }

        var kept: Set<String> = [fallback]
        for alias in entries(of: aliasRoot, walker) {
            if let target = resolveNode(alias, installed: installed, aliasRoot: aliasRoot) { kept.insert(target) }
        }
        return installed.filter { !kept.contains($0) }.map {
            KnownCleanupTarget(path: POSIXWalk.childPath(root, $0), title: "Node \($0)")
        }
    }

    /// Follows nvm aliases (`default` → `lts/*` → `lts/krypton` → `v24.11.0`) to an installed version.
    private static func resolveNode(_ name: String, installed: [String], aliasRoot: String, depth: Int = 0) -> String? {
        guard depth < 6, !name.isEmpty, !name.contains("..") else { return nil }
        if name == "node" || name == "stable" { return installed.last }
        if let wanted = version(name) {
            return installed.last { version($0)!.starts(with: wanted) }
        }
        guard let next = readText(POSIXWalk.childPath(aliasRoot, name)) else { return nil }
        return resolveNode(
            next.trimmingCharacters(in: .whitespacesAndNewlines),
            installed: installed, aliasRoot: aliasRoot, depth: depth + 1
        )
    }

    // MARK: - Helpers

    /// `"v24.11.0"` → `[24, 11, 0]`; `nil` unless every part is a number.
    static func version(_ text: String) -> [Int]? {
        let parts = (text.hasPrefix("v") ? String(text.dropFirst()) : text)
            .split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == parts.count ? numbers : nil
    }

    private static func isRealDirectory(
        _ path: String, _ environment: ProbeEnvironment, _ walker: DirectoryWalker
    ) -> Bool {
        let home = PathValidator.normalize(environment.homeDirectory)
        if AppSupportCacheRules.verifyRealDirectoryChain(path, below: home) != nil { return true }
        if case let .failure(failure) = POSIXWalk.lstatEntry(path) { walker.report(failure) }
        return false
    }

    private static func isDirectory(_ path: String) -> Bool {
        guard case let .success(st) = POSIXWalk.lstatEntry(path) else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func entries(of path: String, _ walker: DirectoryWalker) -> [String] {
        var names: [String] = []
        walker.report(POSIXWalk.forEachEntry(in: path) { names.append($0) })
        return names.sorted()
    }

    private static func readText(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }
}

/// Reports the current targets of one `KnownCleanupKind` as a single expandable row.
public struct KnownCleanupProbe: StorageProbe {
    public let kind: KnownCleanupKind
    public var id: String { kind.rawValue }

    public init(kind: KnownCleanupKind) {
        self.kind = kind
    }

    public func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem] {
        var children: [ScanChildItem] = []
        var permissionErrors = 0
        let appResolver = kind == .staleAppUpdates ? await environment.appResolver() : nil
        let targets = KnownCleanupRules.targets(
            for: kind, environment: environment, appResolver: appResolver, walker: walker
        )
        for target in targets {
            try Task.checkCancellation()
            let summary = try walker.measure(at: target.path)
            permissionErrors += summary.permissionErrorCount
            guard summary.reclaimableBytes >= environment.minimumReportedBytes else { continue }
            children.append(ScanChildItem(
                id: "\(id)::\(target.path)",
                title: target.title,
                bundleIdentifierHint: target.bundleIDHint,
                path: target.path,
                bytes: summary.reclaimableBytes,
                itemCount: summary.itemCount,
                lastModified: summary.mostRecentModificationDate
            ))
        }
        guard !children.isEmpty else { return [] }
        children.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path }

        let text = description
        return [ScanItem(
            id: id,
            title: text.title,
            subtitle: "\(text.note)",
            risk: text.risk,
            category: text.category,
            bytes: children.reduce(0) { $0 + $1.bytes },
            itemCount: children.reduce(0) { $0 + $1.itemCount },
            targetPaths: children.map(\.path),
            children: children,
            iconHint: text.icon,
            lastModified: children.compactMap(\.lastModified).max(),
            permissionErrorCount: permissionErrors,
            alwaysMovesToTrash: kind == .unusedNodeVersions
        )]
    }

    private var description: (title: String, note: String, risk: RiskTier, category: ScanCategory, icon: ScanIconHint) {
        switch kind {
        case .editorExtensionDownloads:
            ("Editor extension downloads", "Already installed", .safe, .developer, .cache)
        case .abandonedEditorInstalls:
            ("Unfinished extension installs", "Never registered by the editor", .safe, .developer, .cache)
        case .googleUpdaterDownloads:
            ("Google Updater downloads", "Re-downloads with the next update", .safe, .caches, .chrome)
        case .oldClaudeCodeVersions:
            ("Old Claude Code versions", "Current version is kept", .safe, .developer, .terminal)
        case .graphicsCaches:
            ("App graphics caches", "Shaders rebuild on next launch", .safe, .caches, .cache)
        case .staleAppUpdates:
            ("Outdated app updates", "Older than the installed app", .safe, .caches, .installer)
        case .nvmDownloads:
            ("nvm downloads", "Node archives already unpacked", .safe, .developer, .terminal)
        case .browserSiteCaches:
            ("Browser site caches", "Offline copies of websites", .review, .caches, .cache)
        case .unusedNodeVersions:
            ("Unused Node versions", "Check .nvmrc files first", .review, .developer, .terminal)
        }
    }
}
