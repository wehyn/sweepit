import Darwin
import Foundation

/// Filesystem entry type accepted by `PathValidator`.
public enum FileEntryKind: String, Codable, Sendable, Equatable {
    case file
    case directory
}

/// Reason a candidate path was rejected by `PathValidator`.
public enum PathValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyOrRelativePath
    case traversalNotAllowed(String)
    case protectedPath(String)
    case outOfAllowedScope(String)
    case symlinkNotAllowed(String)
    case symlinkInParentPath(String)
    case symlinkEscapeDetected(String)
    case itemNotFound(String)
    case unexpectedFileType(path: String, expected: FileEntryKind, actual: String)
    case unsupportedFileType(path: String, actual: String)
    case permissionDenied(String)

    public var errorDescription: String? {
        switch self {
        case .emptyOrRelativePath:
            "Path must be an absolute path."
        case .traversalNotAllowed(let path):
            "Path traversal ('..') is not allowed: \(path)"
        case .protectedPath(let path):
            "Refused to modify protected system or user path: \(path)"
        case .outOfAllowedScope(let path):
            "Path is outside allowed probe scopes: \(path)"
        case .symlinkNotAllowed(let path):
            "Refused to delete symbolic link: \(path)"
        case .symlinkInParentPath(let path):
            "Refused to traverse symbolic link in parent path: \(path)"
        case .symlinkEscapeDetected(let path):
            "Resolved path escapes its allowed scope: \(path)"
        case .itemNotFound(let path):
            "Item no longer exists on disk: \(path)"
        case .unexpectedFileType(let path, let expected, let actual):
            "Item changed type at \(path) (expected \(expected.rawValue), found \(actual))."
        case .unsupportedFileType(let path, let actual):
            "Unsupported special file type (\(actual)) at \(path)."
        case .permissionDenied(let path):
            "Permission denied accessing path: \(path)"
        }
    }
}

/// Defines a single probe-owned filesystem boundary within which removals may occur.
public struct AllowedScope: Equatable, Sendable {
    public let rootPath: String
    public let allowSelfAsContainer: Bool
    public let preserveContainerOnClear: Bool
    public let allowedExtensions: Set<String>?
    public let maxDepthFromRoot: Int?
    public let excludedSubpaths: Set<String>
    /// When `true`, nothing hidden (dot-prefixed) below the root is in scope.
    public let excludesHiddenEntries: Bool

    public init(
        rootPath: String,
        allowSelfAsContainer: Bool = true,
        preserveContainerOnClear: Bool = true,
        allowedExtensions: Set<String>? = nil,
        maxDepthFromRoot: Int? = nil,
        excludedSubpaths: Set<String> = [],
        excludesHiddenEntries: Bool = false
    ) {
        self.rootPath = PathValidator.normalize(rootPath)
        self.allowSelfAsContainer = allowSelfAsContainer
        self.preserveContainerOnClear = preserveContainerOnClear
        self.allowedExtensions = allowedExtensions.map { Set($0.map { $0.lowercased() }) }
        self.maxDepthFromRoot = maxDepthFromRoot
        self.excludedSubpaths = Set(excludedSubpaths.map { PathValidator.normalize($0) })
        self.excludesHiddenEntries = excludesHiddenEntries
    }

    /// Ignores letter case, unlike scope matching: an exclusion must hold however the path is spelled.
    func excludesIgnoringCase(_ path: String) -> Bool {
        let key = PathValidator.foldedKey(path)
        return excludedSubpaths.contains { PathValidator.isSameOrInside(key, PathValidator.foldedKey($0)) }
    }
}

/// A filesystem target that has passed every safety check in `PathValidator`.
public struct ValidatedTarget: Equatable, Sendable {
    public let path: String
    public let kind: FileEntryKind
    /// When `true`, callers should delete contents inside `path` while preserving the directory itself.
    public let preserveContainer: Bool
    public let scopeRoot: String

    public init(path: String, kind: FileEntryKind, preserveContainer: Bool, scopeRoot: String) {
        self.path = path
        self.kind = kind
        self.preserveContainer = preserveContainer
        self.scopeRoot = scopeRoot
    }
}

/// Validates every candidate removal path against protected roots, allowed probe scopes,
/// path traversal, symlinks, symlinked parent components, and disappearance/type-change races.
public struct PathValidator: Sendable {
    public let environment: ProbeEnvironment
    public let allowedScopes: [AllowedScope]

    /// Protected locations are compared by `foldedKey`: APFS ignores letter case and Unicode form, so
    /// `~/library/mail` is `~/Library/Mail`. Allowed scopes and overrides stay case-sensitive.
    private let protectedExactKeys: Set<String>
    private let protectedSubtrees: [(path: String, key: String)]
    /// Sweepit's own bundle. Always refused, including by app-owned validators.
    private let selfBundlePath: String?
    private let selfBundleKeys: [String]
    /// Set only by `forAppOwnedTargets`: lets its exact app-owned scopes reach inside
    /// `appOverridableSubtrees`. No other protected subtree can ever be overridden.
    private let permitsAppOwnedLocations: Bool
    /// Exact project-artifact paths added by `addingProjectArtifactTargets`. Only these exact
    /// paths may sit inside `projectOverridableSubtrees` (~/Documents, ~/Desktop).
    private let projectArtifactPaths: Set<String>

    public init(
        environment: ProbeEnvironment = .live(),
        allowedScopes: [AllowedScope]? = nil,
        selfBundlePath: String? = AppMetadataReaders.currentAppBundlePath()
    ) {
        self.init(
            environment: environment,
            allowedScopes: allowedScopes ?? Self.defaultScopes(for: environment),
            selfBundlePath: selfBundlePath,
            permitsAppOwnedLocations: false,
            projectArtifactPaths: []
        )
    }

    private init(
        environment: ProbeEnvironment,
        allowedScopes: [AllowedScope],
        selfBundlePath: String?,
        permitsAppOwnedLocations: Bool,
        projectArtifactPaths: Set<String>
    ) {
        self.environment = environment
        self.allowedScopes = allowedScopes
        self.protectedExactKeys = Set(Self.buildProtectedExactPaths(for: environment).map(Self.foldedKey))
        self.protectedSubtrees = Self.buildProtectedSubtrees(for: environment).map { ($0, Self.foldedKey($0)) }
        let ownBundle = selfBundlePath.map(Self.normalize)
        self.selfBundlePath = ownBundle
        self.selfBundleKeys = [ownBundle, ownBundle.flatMap { Self.canonicalPath(of: $0, environment: environment) }]
            .compactMap { $0.map(Self.foldedKey) }
        self.permitsAppOwnedLocations = permitsAppOwnedLocations
        self.projectArtifactPaths = projectArtifactPaths
    }

    /// This validator plus one exact scope per project build folder that `ProjectArtifactRules`
    /// still recognises inside `scanRoots`: depth 0, moved as a whole, never emptied in place.
    /// The project root, its sources and anything inside the artifact stay out of scope.
    public func addingProjectArtifactTargets(_ paths: [String], scanRoots: [String]) -> PathValidator {
        let accepted = paths.filter {
            ProjectArtifactRules.isRemovableArtifact($0, scanRoots: scanRoots, environment: environment)
        }
        let scopes = accepted.map {
            AllowedScope(
                rootPath: $0,
                allowSelfAsContainer: true,
                preserveContainerOnClear: false,
                maxDepthFromRoot: 0
            )
        }
        return PathValidator(
            environment: environment,
            allowedScopes: scopes + allowedScopes,
            selfBundlePath: selfBundlePath,
            permitsAppOwnedLocations: permitsAppOwnedLocations,
            projectArtifactPaths: projectArtifactPaths.union(scopes.map(\.rootPath))
        )
    }

    /// This validator plus one exact scope per Application Support cache or `Service Worker`
    /// folder that `AppSupportCacheRules` still confirms right now: depth 0, removed or trashed
    /// as a whole directory. Sibling app data (`Local Storage`, `IndexedDB`, `Cookies`,
    /// `Session Storage`, `databases`, `Preferences`, `vm_bundles`, etc.), the app folder itself,
    /// and `~/Library/Application Support` remain strictly out of scope.
    public func addingAppSupportCacheTargets(_ paths: [String]) -> PathValidator {
        let accepted = paths.filter {
            AppSupportCacheRules.isRemovableSafeCache($0, environment: environment)
                || AppSupportCacheRules.isRemovableServiceWorker($0, environment: environment)
        }
        let scopes = accepted.map {
            AllowedScope(
                rootPath: $0,
                allowSelfAsContainer: true,
                preserveContainerOnClear: false,
                maxDepthFromRoot: 0
            )
        }
        return PathValidator(
            environment: environment,
            allowedScopes: scopes + allowedScopes,
            selfBundlePath: selfBundlePath,
            permitsAppOwnedLocations: permitsAppOwnedLocations,
            projectArtifactPaths: projectArtifactPaths
        )
    }

    /// This validator plus one exact scope per path that `KnownCleanupRules` still returns for `kinds`
    /// right now. Anything else in `paths` stays out of scope.
    public func addingKnownCleanupTargets(_ paths: [String], kinds: Set<KnownCleanupKind>) -> PathValidator {
        let requested = Set(paths)
        let scopes = kinds
            .flatMap { KnownCleanupRules.targets(for: $0, environment: environment) }
            .filter { requested.contains($0.path) }
            .map {
                AllowedScope(
                    rootPath: $0.path,
                    allowSelfAsContainer: true,
                    preserveContainerOnClear: $0.clearsInPlace,
                    maxDepthFromRoot: $0.clearsInPlace ? 1 : 0
                )
            }
        return PathValidator(
            environment: environment,
            allowedScopes: scopes + allowedScopes,
            selfBundlePath: selfBundlePath,
            permitsAppOwnedLocations: permitsAppOwnedLocations,
            projectArtifactPaths: projectArtifactPaths
        )
    }

    /// A validator for one app operation (cache clear or uninstall). Its only scopes are the exact
    /// `targets` that `AppOwnedLocation.classify` recognises: an `.app` directly in an Applications
    /// folder, or a bundle-ID-named entry directly in one of the app-owned Library folders. Every
    /// other path, including other apps' folders, is out of scope. Protected roots, `/System`,
    /// symlinks and Sweepit's own bundle are still refused.
    public static func forAppOwnedTargets(
        _ targets: [String],
        environment: ProbeEnvironment,
        selfBundlePath: String? = AppMetadataReaders.currentAppBundlePath()
    ) -> PathValidator {
        let scopes = targets.compactMap { path -> AllowedScope? in
            guard let kind = AppOwnedLocation.classify(path, environment: environment) else { return nil }
            // Container caches are emptied in place; everything else is moved as a whole.
            let clearsInPlace = kind == .containerCaches
            return AllowedScope(
                rootPath: path,
                allowSelfAsContainer: true,
                preserveContainerOnClear: clearsInPlace,
                maxDepthFromRoot: clearsInPlace ? 1 : 0
            )
        }
        return PathValidator(
            environment: environment,
            allowedScopes: scopes,
            selfBundlePath: selfBundlePath,
            permitsAppOwnedLocations: true,
            projectArtifactPaths: []
        )
    }

    /// Validates `rawPath` before any deletion or Trash operation.
    public func validate(
        _ rawPath: String,
        expectedKind: FileEntryKind? = nil
    ) throws -> ValidatedTarget {
        guard !rawPath.isEmpty,
              rawPath.hasPrefix("/"),
              !rawPath.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
            throw PathValidationError.emptyOrRelativePath
        }
        // A name starting with a combining mark fuses with the "/" before it into one `Character`,
        // which would hide that component from the checks below.
        guard rawPath.count(where: { $0 == "/" }) == rawPath.utf8.count(where: { $0 == UInt8(ascii: "/") }) else {
            throw PathValidationError.outOfAllowedScope(rawPath)
        }

        // Reject any `..` or `.` segment on the raw path BEFORE standardization.
        let rawSegments = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        if rawSegments.contains("..") || rawSegments.contains(".") {
            throw PathValidationError.traversalNotAllowed(rawPath)
        }

        let trimmedRaw = Self.trimTrailingSlashes(rawPath)
        let normalized = Self.normalize(rawPath)
        let matchedScope = matchScope(for: normalized)

        // Check protected roots against both the trimmed raw path and normalized path
        // (catches `/private/etc` as well as `/etc`).
        let overridden = overriddenSubtrees(for: normalized, matchedScope: matchedScope)
        if isProtected(trimmedRaw, overridden: overriddenSubtrees(for: trimmedRaw, matchedScope: matchedScope))
            || isProtected(normalized, overridden: overridden) {
            throw PathValidationError.protectedPath(normalized)
        }

        guard let matchedScope else {
            throw PathValidationError.outOfAllowedScope(normalized)
        }

        // Walk every component from the boundary anchor down to the target using `lstat`
        // so neither the target nor any ancestor inside the user/system boundary can be a symlink.
        let anchor = boundaryAnchor(for: normalized, scopeRoot: matchedScope.rootPath)
        let targetStat = try validateComponentsNoSymlinks(from: anchor, to: normalized)

        let modeType = targetStat.st_mode & S_IFMT
        let actualKind: FileEntryKind
        switch modeType {
        case S_IFLNK:
            throw PathValidationError.symlinkNotAllowed(normalized)
        case S_IFREG:
            actualKind = .file
        case S_IFDIR:
            actualKind = .directory
        default:
            throw PathValidationError.unsupportedFileType(
                path: normalized,
                actual: Self.describeMode(modeType)
            )
        }

        // Belt-and-suspenders realpath containment check against the scope root.
        try verifyRealPathContainment(targetPath: normalized, scopeRoot: matchedScope.rootPath)

        // The path the disk itself reports has the true letter case; the same refusals must hold for it.
        guard let canonical = Self.canonicalPath(of: normalized, environment: environment) else {
            throw PathValidationError.itemNotFound(normalized)
        }
        if isProtected(canonical, overridden: overridden) {
            throw PathValidationError.protectedPath(normalized)
        }
        if matchedScope.excludesIgnoringCase(canonical) {
            throw PathValidationError.outOfAllowedScope(normalized)
        }

        if let expectedKind, actualKind != expectedKind {
            throw PathValidationError.unexpectedFileType(
                path: normalized,
                expected: expectedKind,
                actual: actualKind.rawValue
            )
        }

        let isSelfContainer = (normalized == matchedScope.rootPath)
        let preserveContainer = isSelfContainer && matchedScope.preserveContainerOnClear

        return ValidatedTarget(
            path: normalized,
            kind: actualKind,
            preserveContainer: preserveContainer,
            scopeRoot: matchedScope.rootPath
        )
    }

    /// Opens the folder `target` sits in without following a link anywhere below the home or system root.
    /// The caller closes the result.
    func openParentFolder(of target: ValidatedTarget) throws -> Int32 {
        try AnchoredRemoval.openFolder(
            (target.path as NSString).deletingLastPathComponent,
            below: boundaryAnchor(for: target.path, scopeRoot: target.scopeRoot)
        )
    }

    // MARK: - Default Scopes

    /// Allowed removal boundaries corresponding directly to Sweepit's verified built-in probes.
    public static func defaultScopes(for environment: ProbeEnvironment) -> [AllowedScope] {
        let appleSyncExclusions: Set<String> = [
            environment.homePath("Library/Caches/CloudKit"),
            environment.homePath("Library/Caches/com.apple.bird"),
            environment.homePath("Library/Caches/com.apple.Safari"),
            environment.homePath("Library/Caches/com.apple.nsurlsessiond")
        ]

        return [
            // Dedicated safe container scopes (placed before general ~/Library/Caches so
            // container-preservation flags apply specifically to these roots).
            AllowedScope(
                rootPath: environment.homePath("Library/Developer/Xcode/DerivedData"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Caches/Homebrew"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath(".npm/_cacache"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/pnpm/store"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Caches/Google/Chrome"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Caches/com.spotify.client"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Application Support/discord/Cache"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            // General user caches: ~/Library/Caches itself is NEVER deleted, only non-excluded children.
            AllowedScope(
                rootPath: environment.homePath("Library/Caches"),
                allowSelfAsContainer: false,
                preserveContainerOnClear: true,
                excludedSubpaths: appleSyncExclusions
            ),
            // Home ~/.cache children: ~/.cache itself is protected and never deleted, only direct children.
            AllowedScope(
                rootPath: environment.homePath(".cache"),
                allowSelfAsContainer: false,
                preserveContainerOnClear: false,
                maxDepthFromRoot: 1
            ),
            AllowedScope(
                rootPath: environment.homePath(".Trash"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Logs"),
                allowSelfAsContainer: false,
                preserveContainerOnClear: true
            ),
            // Review-tier scopes.
            AllowedScope(
                rootPath: environment.homePath("Library/Developer/CoreSimulator/Devices"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            ),
            // Single runtime images only: the folder also holds CoreSimulator's own registry.
            AllowedScope(
                rootPath: environment.systemPath("Library/Developer/CoreSimulator/Images"),
                allowSelfAsContainer: false,
                preserveContainerOnClear: false,
                maxDepthFromRoot: 1,
                excludedSubpaths: [environment.systemPath("Library/Developer/CoreSimulator/Images/images.plist")],
                excludesHiddenEntries: true
            ),
            AllowedScope(
                rootPath: environment.homePath("Downloads"),
                allowSelfAsContainer: false,
                preserveContainerOnClear: true,
                allowedExtensions: ["dmg", "pkg", "mpkg"],
                maxDepthFromRoot: 1
            ),
            AllowedScope(
                rootPath: environment.homePath("Library/Application Support/MobileSync/Backup"),
                allowSelfAsContainer: true,
                preserveContainerOnClear: true
            )
        ]
    }

    // MARK: - Protected Roots

    private static func buildProtectedExactPaths(for environment: ProbeEnvironment) -> Set<String> {
        var paths: Set<String> = [
            "/",
            "/System",
            "/Applications",
            "/Applications/Utilities",
            "/Library",
            "/Volumes",
            "/Users",
            "/bin",
            "/sbin",
            "/usr",
            "/etc",
            "/var",
            "/tmp",
            "/private",
            "/private/etc",
            "/private/var",
            "/private/tmp",
            "/opt",
            "/cores",
            "/dev",
            "/Network"
        ]

        // System-root fixture protections.
        let sysRoot = normalize(environment.systemRoot)
        paths.insert(sysRoot)
        for rel in ["System", "Applications", "Applications/Utilities", "Library", "Volumes", "Users"] {
            paths.insert(normalize(environment.systemPath(rel)))
        }

        // User-home protections.
        let home = normalize(environment.homeDirectory)
        paths.insert(home)
        for rel in [
            "Desktop",
            "Documents",
            "Downloads",
            "Pictures",
            "Movies",
            "Music",
            "Public",
            "Applications",
            ".cache",
            "Library",
            "Library/Application Support",
            "Library/Preferences",
            "Library/Keychains",
            "Library/Mail",
            "Library/Messages",
            "Library/Safari",
            "Library/Containers",
            "Library/Group Containers",
            "Library/Caches",
            "Library/Developer",
            "Library/LaunchAgents",
            "Library/Logs",
            "Library/Saved Application State",
            "Library/HTTPStorages",
            "Library/WebKit"
        ] {
            paths.insert(normalize(environment.homePath(rel)))
        }

        return paths
    }

    private static func buildProtectedSubtrees(for environment: ProbeEnvironment) -> [String] {
        var subtrees: [String] = [
            "/System",
            "/Library/Apple",
            "/Applications",
            "/Volumes",
            "/bin",
            "/sbin",
            "/usr",
            "/etc",
            "/private/etc",
            "/dev",
            "/Network",
            normalize(environment.homePath("Desktop")),
            normalize(environment.homePath("Documents")),
            normalize(environment.homePath("Pictures")),
            normalize(environment.homePath("Movies")),
            normalize(environment.homePath("Music")),
            normalize(environment.homePath("Public")),
            normalize(environment.homePath("Applications")),
            normalize(environment.homePath("Library/Preferences")),
            normalize(environment.homePath("Library/Keychains")),
            normalize(environment.homePath("Library/Mail")),
            normalize(environment.homePath("Library/Messages")),
            normalize(environment.homePath("Library/Safari")),
            normalize(environment.homePath("Library/Containers")),
            normalize(environment.homePath("Library/Group Containers")),
            normalize(environment.homePath("Library/Caches/CloudKit")),
            normalize(environment.homePath("Library/Caches/com.apple.bird")),
            normalize(environment.homePath("Library/Caches/com.apple.Safari")),
            normalize(environment.homePath("Library/Caches/com.apple.nsurlsessiond"))
        ]

        if normalize(environment.systemRoot) != "/" {
            for rel in ["System", "Library/Apple", "Applications", "Volumes"] {
                subtrees.append(normalize(environment.systemPath(rel)))
            }
        }

        return subtrees
    }

    /// Protected subtrees that hold app bundles or per-app data. Only validators built by
    /// `forAppOwnedTargets` may reach inside them, and only through an exact app-owned scope.
    private static func appOverridableSubtrees(for environment: ProbeEnvironment) -> Set<String> {
        [
            "/Applications",
            normalize(environment.systemPath("Applications")),
            normalize(environment.homePath("Applications")),
            normalize(environment.homePath("Library/Preferences")),
            normalize(environment.homePath("Library/Containers")),
            normalize(environment.homePath("Library/Group Containers"))
        ]
    }

    /// User folders that may hold project build output. Only an exact scoped artifact path
    /// (`projectArtifactPaths`) may sit inside them; the folders themselves stay protected.
    private static func projectOverridableSubtrees(for environment: ProbeEnvironment) -> Set<String> {
        [
            normalize(environment.homePath("Documents")),
            normalize(environment.homePath("Desktop"))
        ]
    }

    /// Protected subtrees that `matchedScope` lets this exact spelling of `path` sit inside.
    private func overriddenSubtrees(for path: String, matchedScope: AllowedScope?) -> Set<String> {
        guard let matchedScope else { return [] }
        var overridable = permitsAppOwnedLocations ? Self.appOverridableSubtrees(for: environment) : []
        if path == matchedScope.rootPath, projectArtifactPaths.contains(path) {
            overridable.formUnion(Self.projectOverridableSubtrees(for: environment))
        }
        return overridable.filter { path.hasPrefix($0 + "/") }
    }

    private func isProtected(_ path: String, overridden: Set<String>) -> Bool {
        let key = Self.foldedKey(path)
        if protectedExactKeys.contains(key) || UserCacheRules.isRefused(path, environment: environment) {
            return true
        }
        if selfBundleKeys.contains(where: { Self.isSameOrInside(key, $0) }) {
            return true
        }
        return protectedSubtrees.contains { subtree in
            guard Self.isSameOrInside(key, subtree.key) else { return false }
            return key == subtree.key || !overridden.contains(subtree.path)
        }
    }

    // MARK: - Scope Matching

    private func matchScope(for normalizedPath: String) -> AllowedScope? {
        for scope in allowedScopes {
            if normalizedPath == scope.rootPath {
                if scope.allowSelfAsContainer {
                    return scope
                }
                continue
            }

            let prefix = scope.rootPath == "/" ? "/" : scope.rootPath + "/"
            guard normalizedPath.hasPrefix(prefix) else { continue }

            // Check scope exclusions.
            let isExcluded = scope.excludedSubpaths.contains { excluded in
                normalizedPath == excluded || normalizedPath.hasPrefix(excluded + "/")
            }
            if isExcluded {
                continue
            }
            // Excluded only when ignoring case: refuse outright instead of trying the next scope.
            if scope.excludesIgnoringCase(normalizedPath) {
                return nil
            }

            // Check relative depth limit if configured.
            let relative = String(normalizedPath.dropFirst(prefix.count))
            let depth = relative.split(separator: "/", omittingEmptySubsequences: true).count
            if let maxDepth = scope.maxDepthFromRoot, depth > maxDepth {
                continue
            }
            if scope.excludesHiddenEntries,
               relative.utf8.split(separator: UInt8(ascii: "/")).contains(where: { $0.first == UInt8(ascii: ".") }) {
                continue
            }

            // Check allowed extensions if configured.
            if let allowedExtensions = scope.allowedExtensions {
                let ext = (normalizedPath as NSString).pathExtension.lowercased()
                guard allowedExtensions.contains(ext) else {
                    continue
                }
            }

            return scope
        }
        return nil
    }

    // MARK: - Symlink & Containment Checks

    private func boundaryAnchor(for targetPath: String, scopeRoot: String) -> String {
        let home = Self.normalize(environment.homeDirectory)
        if targetPath == home || targetPath.hasPrefix(home + "/") {
            return home
        }
        let sysRoot = Self.normalize(environment.systemRoot)
        if sysRoot != "/", (targetPath == sysRoot || targetPath.hasPrefix(sysRoot + "/")) {
            return sysRoot
        }
        // `/var` is itself a symlink, so the walk starts at the per-user cache folder.
        if let userCache = environment.userCacheDirectory.map(Self.normalize), targetPath.hasPrefix(userCache + "/") {
            return userCache
        }
        if scopeRoot.hasPrefix("/") {
            return "/"
        }
        return scopeRoot
    }

    private func validateComponentsNoSymlinks(from anchor: String, to targetPath: String) throws -> stat {
        // First verify the anchor itself is not a symlink (unless it is "/").
        if anchor != "/" {
            var anchorStat = stat()
            guard lstat(anchor, &anchorStat) == 0 else {
                throw mapStatError(errno, path: anchor, targetPath: targetPath)
            }
            if (anchorStat.st_mode & S_IFMT) == S_IFLNK {
                throw PathValidationError.symlinkInParentPath(anchor)
            }
            if anchor == targetPath {
                return anchorStat
            }
        }

        let prefix = anchor == "/" ? "/" : anchor + "/"
        guard targetPath.hasPrefix(prefix) else {
            throw PathValidationError.outOfAllowedScope(targetPath)
        }

        let remainder = String(targetPath.dropFirst(prefix.count))
        let components = remainder.split(separator: "/", omittingEmptySubsequences: true)
        var current = anchor

        for (index, component) in components.enumerated() {
            current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            var st = stat()
            guard lstat(current, &st) == 0 else {
                throw mapStatError(errno, path: current, targetPath: targetPath)
            }

            let isLast = (index == components.count - 1)
            let modeType = st.st_mode & S_IFMT

            if modeType == S_IFLNK {
                if isLast {
                    throw PathValidationError.symlinkNotAllowed(current)
                } else {
                    throw PathValidationError.symlinkInParentPath(current)
                }
            }

            if isLast {
                return st
            }
        }

        throw PathValidationError.itemNotFound(targetPath)
    }

    private func verifyRealPathContainment(targetPath: String, scopeRoot: String) throws {
        guard let resolvedScope = Self.resolveRealPath(scopeRoot) else {
            throw PathValidationError.itemNotFound(scopeRoot)
        }

        if targetPath == scopeRoot {
            guard let resolvedTarget = Self.resolveRealPath(targetPath),
                  resolvedTarget == resolvedScope else {
                throw PathValidationError.symlinkEscapeDetected(targetPath)
            }
            return
        }

        let parent = (targetPath as NSString).deletingLastPathComponent
        guard let resolvedParent = Self.resolveRealPath(parent) else {
            throw PathValidationError.itemNotFound(targetPath)
        }

        let inScope = (resolvedParent == resolvedScope)
            || resolvedParent.hasPrefix(resolvedScope == "/" ? "/" : resolvedScope + "/")
        if !inScope {
            throw PathValidationError.symlinkEscapeDetected(targetPath)
        }
    }

    private func mapStatError(_ err: Int32, path: String, targetPath: String) -> PathValidationError {
        switch err {
        case EACCES, EPERM:
            .permissionDenied(path)
        default:
            .itemNotFound(targetPath)
        }
    }

    static func resolveRealPath(_ path: String) -> String? {
        guard let cString = realpath(path, nil) else {
            return nil
        }
        defer { free(cString) }
        return String(cString: cString)
    }

    /// The on-disk spelling of `path`, or `nil` when it is missing. The home, system and user cache
    /// roots keep the spelling the rules use (`/var/…` rather than `/private/var/…`).
    static func canonicalPath(of path: String, environment: ProbeEnvironment) -> String? {
        guard let resolved = resolveRealPath(path) else { return nil }
        let roots = [environment.homeDirectory, environment.systemRoot, environment.userCacheDirectory]
            .compactMap { $0.map(normalize) }
        for root in roots where root != "/" {
            guard let resolvedRoot = resolveRealPath(root), isSameOrInside(resolved, resolvedRoot) else { continue }
            return root + String(decoding: resolved.utf8.dropFirst(resolvedRoot.utf8.count), as: UTF8.self)
        }
        return resolved
    }

    /// Equal for every spelling a case-insensitive volume treats as the same name. For refusals only.
    static func foldedKey(_ path: String) -> String {
        path.decomposedStringWithCanonicalMapping
            .folding(options: .caseInsensitive, locale: nil)
            .decomposedStringWithCanonicalMapping
    }

    /// Byte-wise, so a combining mark after a "/" cannot hide the boundary.
    static func isSameOrInside(_ key: String, _ root: String) -> Bool {
        let rest = key.utf8.dropFirst(root.utf8.count)
        return key.utf8.starts(with: root.utf8) && (rest.isEmpty || rest.first == UInt8(ascii: "/"))
    }

    static func normalize(_ path: String) -> String {
        trimTrailingSlashes((path as NSString).standardizingPath)
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func describeMode(_ modeType: mode_t) -> String {
        switch modeType {
        case S_IFREG: "file"
        case S_IFDIR: "directory"
        case S_IFLNK: "symlink"
        case S_IFIFO: "fifo"
        case S_IFSOCK: "socket"
        case S_IFCHR: "character-device"
        case S_IFBLK: "block-device"
        default: "unknown"
        }
    }
}
